# frozen_string_literal: true

module Agents
  module Workflows
    # CYRA-1030 — «Rimanda allo staging»: un rilascio fermo in produzione per un difetto nel codice
    # preparato torna alla prova, che preparerà un codice nuovo.
    #
    # «Riprova» (Unblock) riapre solo la produzione, sullo stesso codice sigillato: il guasto si ripete.
    # Annullare butterebbe via triage, piano e codice già approvati. Qui si cancella il tentativo in
    # produzione E la conclusione della prova — data, verifica, numero sigillato, prova del rilascio
    # ancora aperta — così niente di vecchio può far ripartire la produzione sul codice difettoso, e
    # la fila dei rilasci del repository (ProductionLock) si libera. Decide il CTO effettivo.
    class SendBackToStaging < ApplicationService
      include CtoGate
      include ConcludedTicketGate

      # Attributi della produzione da azzerare: avvio, fine e autore. Diretti e non con
      # #send_phase_back_to_work!, che chiede un avvio scritto — dopo un rilascio fallito
      # ReportFailure e MarkStale l'hanno già azzerato.
      PRODUCTION_CLEARED = {
        closer_production_started_at: nil, closer_production_completed_at: nil,
        closer_production_by_host_id: nil, closer_production_by_service_account_id: nil
      }.freeze

      # La prova che la prova era riuscita (Staging::VerifyMerge): lasciarla vorrebbe dire una
      # produzione proposta prima che la prova sia rifatta.
      STAGING_PROOF_CLEARED = {
        closer_staging_verified_at: nil, closer_staging_next_check_at: nil,
        closer_staging_last_error_code: nil, closer_staging_checks_count: 0
      }.freeze

      def initialize(workflow:, actor:, now: Time.current, client: nil)
        @workflow = workflow
        @actor = actor
        @now = now
        @client = client
      end

      def call
        return forbidden unless authorized_cto?
        return concluded_ticket if concluded_ticket?
        return not_stopped unless @workflow.stopped_in_production?

        # CYRA-1092 — le versioni del deposito si leggono PRIMA di bloccare la lavorazione: una lettura
        # lenta non deve tenerla ferma per gli altri. Senza, il numero di prova non si sceglie: potrebbe
        # ricadere su una prova fatta a mano, e il rilascio sarebbe respinto.
        @tags = published_tags
        return tags_unreadable if @tags.nil?

        sent_back = false
        ApplicationRecord.transaction do
          @workflow.lock!
          # Due clic ravvicinati: il secondo trova la lavorazione già in coda per la prova, e non la
          # rimanda indietro una seconda volta.
          return not_stopped unless @workflow.stopped_in_production?

          landed_at = @workflow.closer_staging_verified_at || @now
          @workflow.update!(**Agents::Workflow.cleared_block(@now), **PRODUCTION_CLEARED, **STAGING_PROOF_CLEARED)
          # Lo stesso gesto del rifiuto della revisione (Ticketing::RejectReview): la fase conclusa
          # torna al lavoro. Una prova mai avviata non ha niente da rifare: non si tocca niente.
          raise ActiveRecord::Rollback unless @workflow.send_phase_back_to_work!("closer_staging")

          @workflow.reload
          raise ActiveRecord::Rollback unless release_numbers!(landed_at)

          close_live_probes!
          sent_back = true
        end
        unless sent_back
          @workflow.reload
          return @number_taken ? number_taken : not_stopped
        end

        project_status
        Result.ok(@workflow)
      end

      private

      # L'assegnazione della produzione conserva il vecchio punto di codice, e Releases::Assign la
      # riusa sempre: va tolta, e la prossima leggerà il commit della nuova prova. Il numero di prova
      # avanza (beta.1 → beta.2): quello vecchio è già pubblicato e verrebbe rifiutato. Il numero
      # definitivo resta: l'intestazione delle novità sul codice già unito lo usa, e `landed_at` lo dice a
      # Releases::Assign, che altrimenti lo rinumererebbe se un rilascio più alto fosse già stato unito.
      # CYRA-1367 — unless its stable tag is already published: a tag never moves, so the next free patch.
      def release_numbers!(landed_at)
        Agents::ReleaseAssignment.where(workflow: @workflow, execution_phase: "closer_production").destroy_all

        staging = Agents::ReleaseAssignment.find_by(workflow: @workflow, execution_phase: "closer_staging")
        staging.nil? || advance_beta!(staging, staging.landed_at || landed_at)
      end

      # Lo stesso protocollo di Releases::Assign: la corsa con un'altra lavorazione che prende lo stesso
      # nome la perde l'indice unico del repository, si rilegge e si riprova una volta. In un punto di
      # salvataggio, perché il nome rifiutato non annulli tutto il rimando.
      def advance_beta!(staging, landed_at)
        attempt_number = 0
        current = staging_base(staging)
        begin
          attempt_number += 1
          base = free_base(staging, current)
          # A new number has no heading on the main line yet: the new staging writes it.
          landed = base == current ? landed_at : nil
          version = next_beta(staging, base)
          ApplicationRecord.transaction(requires_new: true) { staging.update!(version:, landed_at: landed) }
          true
        rescue ActiveRecord::RecordNotUnique
          staging.restore_attributes
          retry if attempt_number < Agents::Releases::Assign::ATTEMPTS

          @number_taken = true
          false
        end
      end

      # Il successivo al più alto già preso per quella versione, non solo al proprio: un nome già
      # assegnato altrove violerebbe l'indice unico del repository. CYRA-1092 — e al più alto già nel
      # deposito, anche fatto a mano: quel tag esiste già e la pubblicazione verrebbe respinta.
      def next_beta(staging, base)
        taken = Agents::ReleaseAssignment.where(github_repository_id: staging.github_repository_id)
                                         .where("version LIKE ?", "#{base}-beta.%").pluck(:version)
                                         .map { |version| version[/-beta\.(\d+)\z/, 1].to_i }
        published = Agents::Releases::NextVersion.highest_beta(@tags, base)
        "#{base}-beta.#{[ taken.max.to_i, published ].max + 1}"
      end

      def staging_base(staging) = staging.version.sub(/-beta\.\d+\z/, "")

      # CYRA-1367 — the stable number stays while its tag is not published. Once published, the next patch
      # nobody uses: no tag (stable or trial) and no other workflow of this repository holding it.
      # CYRA-1331 — a number whose run is gone still holds its name.
      def free_base(staging, base)
        return base unless @tags.include?(base)

        held = Agents::ReleaseAssignment.where(github_repository_id: staging.github_repository_id)
                                        .not_of(@workflow).pluck(:version)
                                        .map { |version| version.sub(/-beta\.\d+\z/, "") }
        used = held + @tags.map { |tag| tag.sub(/-beta\.\d+\z/, "") }
        major, minor, patch = base.delete_prefix("v").split(".").map(&:to_i)
        patch += 1 while used.include?("v#{major}.#{minor}.#{patch}")
        "v#{major}.#{minor}.#{patch}"
      end

      # I tag del repository del progetto; nil se GitHub non risponde. Nessun repository collegato:
      # niente da leggere, e nessun numero di prova da avanzare.
      def published_tags
        repository = @workflow.ticket.project.github_repository
        return [] if repository.nil?

        (@client || Github::Client.new).tags(repository.github_installation_id, repository.full_name)
      rescue Github::Client::Error => e
        @github_error = e.code
        nil
      end

      # Una prova del rilascio ancora aperta verrebbe riusata (Probes::Bind) col vecchio codice. Si
      # chiude scrivendo che l'ha chiusa una persona, come «Segna come rilasciato».
      def close_live_probes!
        @workflow.probes.live.find_each do |probe|
          probe.update!(closed_at: @now, next_check_at: nil,
                        evidence: probe.evidence.to_h.merge("closed_by" => "human", "account_id" => @actor&.id,
                                                            "at" => @now, "reason" => "sent_back_to_staging"))
        end
      end

      # La parola sul ticket torna quella della prova. Dopo il commit, come in Staging::VerifyMerge: un
      # ticket senza destinazione configurata non deve annullare un rimando già deciso.
      def project_status
        outcome = StatusProjection.call(workflow: @workflow, actor: @actor)
        return unless outcome.err?

        Rails.logger.warn("SendBackToStaging: stato non riallineato (workflow=#{@workflow.id}, " \
                          "code=#{outcome.error.code})")
      end

      def not_stopped
        Result.err(AppError.new("La lavorazione non è ferma in produzione",
                                code: "R409-WORKFLOW-017", status: :conflict))
      end

      # Lo stesso errore di Releases::NextVersion: la lavorazione resta ferma e il rimando si riprova.
      def tags_unreadable
        Result.err(AppError.new("Non è stato possibile leggere le versioni già uscite",
                                code: "R409-WORKFLOW-008", status: :conflict, details: { github: @github_error }))
      end

      def number_taken
        Result.err(AppError.new("Il numero di versione è stato assegnato a un'altra lavorazione",
                                code: "R409-WORKFLOW-009", status: :conflict))
      end
    end
  end
end
