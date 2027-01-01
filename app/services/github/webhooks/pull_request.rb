# frozen_string_literal: true

module Github
  module Webhooks
    # Evento `pull_request` (opened/closed/reopened/edited/...): upsert della PR agganciata al ticket
    # (prefisso KEY-N in head_ref/titolo/body) e registrazione degli eventi ticket sulle TRANSIZIONI di
    # stato (idempotente: la stessa consegna ripetuta non raddoppia gli eventi). PR merged + repo
    # `autoclose_on_merge` → porta il ticket in stato done.
    #
    # CYRA-1260 — the ticket link, the timeline events and the autoclose only apply to a pull request
    # coming from inside the repository (see trusted_source?). An external one is still recorded,
    # without a ticket.
    class PullRequest < Base
      # Il numero della proposta finisce in una colonna intera da 4 byte: oltre, il salvataggio
      # solleva RangeError invece di scrivere (CYRA-720).
      NUMBER_RANGE = (1..2_147_483_647)

      # Author roles GitHub reports for people with access to the repository.
      TRUSTED_ASSOCIATIONS = %w[OWNER MEMBER COLLABORATOR].freeze

      def call
        repo = repository
        return Result.ok(nil) if repo.nil? || !repo.sync_enabled?

        pr = object_at(@payload, "pull_request")
        number = value_at(pr, "number")
        # Il numero è la chiave della proposta dentro il repo: se non è un numero scrivibile la
        # consegna non è utilizzabile e si lascia cadere. Senza questa guardia un payload malformato
        # arrivava fino al salvataggio e sollevava lì (CYRA-720).
        return Result.ok(nil) unless number.to_s.match?(/\A\d+\z/) && NUMBER_RANGE.cover?(number.to_i)

        ticket = trusted_source?(repo, pr) ? ticket_for(pr) : nil
        record, previous_state = upsert_pull(repo, pr, number, ticket)
        return Result.ok(nil) if record.nil?

        register_events(ticket, record, previous_state, number) if ticket
        autoclose(repo, ticket, record, previous_state) if ticket

        Result.ok(record)
      end

      private

      # CYRA-1260 — anyone can open a pull request on a public repository and name a ticket in it.
      # Trusted means the head branch lives in this same repository (pushing it takes write access),
      # or GitHub reports the author as owner, member or collaborator (a fork of someone with access).
      # The author role alone would not cover the automation, which opens pull requests as an app.
      # Missing or malformed data counts as external: a gap in the payload must not open a way in.
      def trusted_source?(repo, pr)
        head_repo_id = value_at(pr, "head", "repo", "id")
        return true if head_repo_id.present? && head_repo_id.to_s == repo.repo_id.to_s

        TRUSTED_ASSOCIATIONS.include?(value_at(pr, "author_association"))
      end

      def ticket_for(pr)
        ticket_from(value_at(pr, "head", "ref"), value_at(pr, "title"), value_at(pr, "body"))
      end

      # Idempotente sulla race di creazione: GitHub consegna gli webhook at-least-once, quindi due
      # consegne concorrenti della stessa PR provano entrambe a scrivere la stessa riga. La seconda
      # fallisce in uno di due modi, secondo il timing: `RecordInvalid` (la validazione di unicità
      # vede la riga gemella già committata) o `RecordNotUnique` (la validazione passa ma l'INSERT
      # colpisce l'indice unico repository_id+number — è quel che si è visto in produzione). In
      # entrambi i casi la riga già scritta viene recuperata e aggiornata invece di propagare
      # l'errore (CYRA-199), come Errors::Ingest::Record fa per event_id. Al retry previous_state è
      # lo stato scritto dall'altra consegna, così register_events non raddoppia l'evento di
      # transizione. Ogni altra validazione fallita resta un errore vero e viene ri-sollevata.
      def upsert_pull(repo, pr, number, ticket)
        record = repo.pull_requests.find_or_initialize_by(number: number)
        previous_state = record.new_record? ? nil : record.state
        assign_pull_attributes(record, pr, number, ticket)
        # L'indirizzo della proposta è obbligatorio sulla riga: se la consegna non lo porta e non c'è
        # già scritto non c'è niente da salvare. Si lascia cadere invece di far fallire la lavorazione
        # su una validazione (CYRA-720) — le altre validazioni restano errori veri, vedi sotto.
        return nil if record.html_url.blank?

        # Its own savepoint: the receipt holds a transaction open, and a refused INSERT would abort it
        # before the rescue below can read the row of the twin delivery.
        Github::PullRequest.transaction(requires_new: true) { record.save! }
        [ record, previous_state ]
      rescue ActiveRecord::RecordNotUnique, ActiveRecord::RecordInvalid => e
        raise if e.is_a?(ActiveRecord::RecordInvalid) && !e.record.errors.of_kind?(:number, :taken)

        record = repo.pull_requests.find_by!(number: number)
        previous_state = record.state
        assign_pull_attributes(record, pr, number, ticket)
        record.save!
        [ record, previous_state ]
      end

      # I metadati descrittivi non si azzerano: una consegna che non li porta (o li porta nella forma
      # sbagliata, che dopo CYRA-720 vale come non portati) lascia in piedi quel che una consegna sana
      # aveva già scritto, invece di cancellarlo. Stessa scelta già in uso per titolo, indirizzo e
      # collegamento al ticket. Fuori dalla regola resta merged_at: lì il valore vuoto è informativo
      # (proposta non unita) e deve poter tornare indietro.
      #
      # CYRA-1253 — stato e merged_at li scrive solo una consegna non anteriore a quella già
      # registrata: una vecchia che dava la proposta aperta, arrivata dopo l'unione, la riapriva, e la
      # consegna successiva registrava l'unione una seconda volta e riprovava a chiudere il ticket. Il
      # confronto va fatto prima di assign_head_sha, che sposta l'orario salvato.
      def assign_pull_attributes(record, pr, number, ticket)
        stale = stale_delivery?(record, pr)
        record.assign_attributes(
          title: value_at(pr, "title").presence || record.title.presence || "##{number}",
          head_ref: value_at(pr, "head", "ref").presence || record.head_ref,
          base_ref: value_at(pr, "base", "ref").presence || record.base_ref,
          html_url: value_at(pr, "html_url").presence || record.html_url,
          github_id: value_at(pr, "id").presence || record.github_id,
          author_login: value_at(pr, "user", "login").presence || record.author_login
        )
        record.assign_attributes(state: state_for(pr), merged_at: value_at(pr, "merged_at")) unless stale
        assign_head_sha(record, pr)
        record.ticket = ticket if ticket # non azzera un link già presente se il webhook non lo porta
      end

      # CYRA-600 — gli webhook arrivano at-least-once e FUORI ORDINE: una consegna vecchia che
      # sovrascrive una nuova farebbe tornare indietro il codice annotato, e chi guarda vedrebbe un
      # commit che non è più la testa. Quindi si scrive solo se la consegna non è anteriore a quella
      # già registrata.
      #
      # Un payload senza orario non si può ordinare: in quel caso si scrive solo a colonna vuota,
      # mai sopra un valore che qualcuno ha già messo con un orologio in mano.
      #
      # Lo stesso confronto protegge anche stato e merged_at (CYRA-1253), vedi assign_pull_attributes.
      def assign_head_sha(record, pr)
        delivery_time = parse_time(value_at(pr, "updated_at"))
        return if delivery_time.nil? && record.head_sha.present?
        return if stale_delivery?(record, pr)

        sha = value_at(pr, "head", "sha")
        record.head_sha = sha if sha.present?
        record.github_updated_at = delivery_time if delivery_time
      end

      # Anteriore in senso stretto: a parità di orario la consegna non si scarta. Senza orario non si
      # può ordinare, quindi non vale come vecchia.
      def stale_delivery?(record, pr)
        delivery_time = parse_time(value_at(pr, "updated_at"))
        delivery_time.present? && record.github_updated_at.present? && delivery_time < record.github_updated_at
      end

      # Un orario illeggibile (o impossibile, tipo un mese 13) vale come consegna senza orario: non si
      # può ordinare, ma non deve far fallire tutto il resto della consegna.
      def parse_time(value)
        value.present? ? Time.zone.parse(value.to_s) : nil
      rescue ArgumentError
        nil
      end

      def state_for(pr)
        return :merged if value_at(pr, "merged") == true
        return :closed if value_at(pr, "state") == "closed" || value_at(@payload, "action") == "closed"

        :open
      end

      # Eventi sulle transizioni: aperto (record nuovo) / mergiato / chiuso-non-mergiato. Un solo evento
      # per transizione → niente doppioni sulle consegne ripetute o sull'apertura fatta da CloseYourIt.
      def register_events(ticket, record, previous_state, number)
        if record.state_merged? && previous_state != "merged"
          record_activity(ticket, "pull_request_merged", number:)
        elsif record.state_closed? && previous_state != "closed"
          record_activity(ticket, "pull_request_closed", number:)
        elsif value_at(@payload, "action") == "opened" && previous_state.nil?
          record_activity(ticket, "pull_request_opened", number:)
        end
      end

      def autoclose(repo, ticket, record, previous_state)
        return unless repo.autoclose_on_merge? && record.state_merged? && previous_state != "merged"

        status = repo.project.organization.ticket_statuses.active.where(category: :done).ordered.first
        # CYRA-613 — anche questo ramo era muto: il codice veniva unito, il ticket restava aperto, e
        # da fuori era identico a una chiusura riuscita. Se l'organizzazione non ha uno stato «Fatto»
        # attivo non c'e' dove portare il ticket, e va detto invece che taciuto.
        if status.nil?
          record_activity(ticket, "pull_request_autoclose_declined", number: record.number,
                                  reason: "no_done_status")
          return
        end

        # CYRA-609 — a refused closure (open prerequisites) stays written on the ticket, or it would look like a closed one.
        result = Ticketing::ChangeStatus.call(organization: repo.project.organization, ticket:,
                                              status_id: status.id, channel: :webhook)
        return if result.ok?

        Rails.logger.info("[github.autoclose] rifiutata: #{result.error.code} ticket=#{ticket.code}")
        record_activity(ticket, "pull_request_autoclose_declined", number: record.number,
                                reason: result.error.code)
      end
    end
  end
end
