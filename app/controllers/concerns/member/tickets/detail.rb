# frozen_string_literal: true

module Member
  module Tickets
    # CYRA-739 — the page of ONE ticket and its panels: tabs, history, dependencies, the same incident in
    # other projects, advice. It loads more than any other page: each panel says when it is worth a query.
    module Detail
      extend ActiveSupport::Concern

      # Schede della show (CYRA-219). "detail" è il default e il fallback di qualunque valore ignoto.
      # "analysis" è l'analisi tecnica (CYRA-259): fuori dal dettaglio, dove faceva muro di testo in
      # coda al corpo non tecnico, e col markdown reso.
      #
      # "report" è il resoconto di lavorazione (CYRA-265). A differenza delle altre **compare solo se il
      # resoconto esiste**: gli altri quattro contenuti o ci sono sempre (dettaglio) o hanno qualcosa da
      # dire anche da vuoti ("nessuna analisi tecnica", "nessun commento"). Un resoconto non c'è finché
      # qualcuno non lo scrive, e una scheda che si apre sul nulla è una scheda in più da provare.
      # "changes" (CYRA-1135) shows the code of the ticket's pull request, only once there is one.
      TABS = %w[detail analysis report changes questions discussion].freeze

      # Tetto dei candidati nel select "Dipendenze" (CYRA-82): `limit` per non riversare migliaia di
      # <option> nel select.
      DEPENDENCY_CANDIDATES_LIMIT = 100

      def show
        # Tre schede sulla STESSA pagina (CYRA-219), scelte da ?tab= e rese server-side: nessun componente
        # JS nuovo, indirizzo condivisibile, Turbo rende lo scambio istantaneo. Whitelist: un tab ignoto
        # torna al dettaglio invece di rendere una scheda vuota.
        @tab = TABS.include?(params[:tab]) ? params[:tab] : "detail"
        # Preload allegati ticket + scenari/DoD + commenti (autore + allegati) + eventi (attori): no N+1.
        @ticket = visible.tickets.with_attached_files
                                         .includes(:scenarios, :conditions, :acceptance_items, lease: :account)
                                         .find(params[:id])
        return render_history if params[:section] == "history"

        # CYRA-1146 — before rendering, so this page's bell already shows the new count.
        ::Notifications::MarkRead.call(account: Current.account, organization: Current.organization, subjects: [ @ticket ])

        @voted = @ticket.votes.exists?(account_id: Current.account.id)
        @watching = @ticket.subscriptions.exists?(account_id: Current.account.id)
        @watchers_count = @ticket.subscriptions.count
        @active_lease = @ticket.active_lease
        load_discussion if @tab == "discussion"
        @comments_count ||= @ticket.comments.count
        # La sidebar richiede soltanto gli estremi. La cronologia completa vive nel frame
        # del dialog e non viene più materializzata ad ogni apertura/cambio scheda.
        events = @ticket.events.chronological.includes(:actor, :true_actor)
        @created_event = events.find_by(action: "created") || events.first
        @last_event = events.last
        # CYRA-941 — help desk requests that became this ticket or joined it. They hold a visitor's
        # words: only who manages the help desk on the project sees them.
        @helpdesk_requests = can?("helpdesk.manage", scope: @ticket.project) ? @ticket.helpdesk_requests.order(created_at: :desc) : []
        # CYRA-1352 — the projects this ticket can move to: visible, and where the viewer edits tickets.
        @move_targets = can?("tickets.edit", scope: @ticket.project) ? move_targets : []
        # Collegamenti ticket↔ticket (gate duplicati), letti da entrambe le direzioni.
        @links = Connections::TicketLink.involving(@ticket)
                                        .includes(ticket: [ :project, :status ], related: [ :project, :status ])
                                        .order(:created_at)
        # CYRA-789 — anti-BOLA in lettura, come per le dipendenze: il gate duplicati collega ticket di
        # progetti DIVERSI di proposito (source_ticket_id), quindi l'altro capo può stare dove chi
        # guarda non ha accesso. Il Set permette al partial di oscurare code/title/stato/link di quei
        # capi — resta il fatto che un collegamento esiste, sparisce l'identità. Una sola query (pluck),
        # su entrambe le colonne perché il collegamento si legge da tutti e due i versi.
        @visible_linked_ticket_ids = visible.tickets
                                     .where(id: @links.flat_map { |link| [ link.ticket_id, link.related_id ] }.uniq)
                                     .pluck(:id).to_set
        # Dipendenze/prerequisiti del ticket (CYRA-82): i blocker col loro status, per evidenziare
        # done vs aperto. `@dependency_candidates` popola il select "aggiungi" (vuoto se non gestisce).
        # CYRA-399 — lo stesso identico titolo su progetti diversi: tre ticket con
        # `ConnectionNotEstablished` erano un solo incidente di database, e nessuno lo segnalava.
        # Solo ticket APERTI e solo dentro lo scope visibile, altrimenti la riga rivelerebbe
        # l'esistenza di ticket di progetti che chi guarda non vede.
        @same_incident = same_incident_tickets(@ticket)
        @dependencies = @ticket.dependencies.includes(blocker: [ :project, :status ]).order(:created_at)
        @dependency_candidates = dependency_candidates(@ticket)
        # CYRA-1086 — only people who see the project can be named reporter.
        @reporter_options = ::Alerting::Recipients.for(project: @ticket.project).order(:name)
        # Anti-BOLA in lettura: un blocker cross-project (ammesso dal model) può stare in un progetto NON
        # visibile a chi guarda A. Il Set dei blocker visibili permette al partial di oscurare code/title/
        # link di quelli fuori scope — resta lo stato (bloccato o no), sparisce l'identità: niente leak
        # intra-org del titolo di un ticket di un progetto non assegnato. Una sola query (pluck).
        @visible_blocker_ids = visible.tickets.where(id: @dependencies.map(&:blocker_id)).pluck(:id).to_set
        # Ticket raccolti sotto questo epic (CYRA-223). Query solo sugli epic: su un ticket qualsiasi
        # la card non viene resa e caricarli sarebbe lavoro buttato.
        @children = @ticket.kind_epic? ? @ticket.children.includes(:project, :status).to_a : []
        # CYRA-782 — one count, on every tab: the strip always shows it.
        @pending_questions = readable_ticket_questions.open.count
        # Only a question someone marked as blocking stops the ticket. The notice says so on every tab: the
        # reader must not have to open the right one to find out.
        @blocking_questions = readable_ticket_questions.blocking_open.count
        # Resoconto di lavorazione (CYRA-265). `reorder` e non `order`: l'associazione ha già un
        # order(:version) ASCENDENTE e un secondo order ci si ACCODA invece di sostituirlo — la stessa
        # trappola documentata in Ticketing::RecordReport#current, che qui mostrerebbe la stesura numero
        # 1 spacciandola per quella corrente.
        reports = @ticket.reports.reorder(version: :desc)
        @report = @tab == "report" ? reports.first : reports.select(:id, :version).first
        # Lo storico mostra soltanto metadati: i corpi delle versioni precedenti si leggono
        # sulla loro pagina dedicata, mai tutti insieme nella scheda corrente.
        @reports = @tab == "report" ? reports.select(:id, :ticket_id, :version, :source, :author_name).to_a : []
        @previous_report = @tab == "report" && @reports.size > 1 ? reports.offset(1).first : nil
        # `?tab=report` su un ticket che non ha resoconti torna al dettaglio invece di aprire una scheda
        # vuota: stesso trattamento di un tab ignoto.
        @tab = "detail" if @tab == "report" && @report.nil?
        @changes_pull_request = changes_pull_request
        @tab = "detail" if @tab == "changes" && @changes_pull_request.nil?
        @advice = @tab == "detail" ? advice_lines_of(@ticket) : []
        # CYRA-1163 — the cards of the description's links, on the tab that shows the description.
        @link_previews = @tab == "detail" ? ::Ticketing::LinkPreviews::ForTicket.call(ticket: @ticket) : []
        @review_evidence_tab = review_evidence_tab if @ticket.status.review_gate?
        # Log collegati manualmente (Logs::Link, CYRA-163): backlink di sola lettura, stesso cap delle
        # altre liste di log correlati (related_logs in Member::Monitoring::LogEntriesController).
        @linked_log_entries = @ticket.linked_log_entries.recent.limit(50)
        load_questions_tab if @tab == "questions"
        @changes = ::Github::PullRequestChanges.call(pull_request: @changes_pull_request) if @tab == "changes"
        @referral_prompt = offer_referral_prompt
      end

      private

      def move_targets
        visible.projects.where.not(id: @ticket.project_id).order(:name)
               .select { |project| can?("tickets.edit", scope: project) }
      end

      # CYRA-1162 — the request to recommend the app is decided only here, on a page the person opened:
      # the reservation is one UPDATE, so two pages opened together show it once. Nil = nothing to show.
      def offer_referral_prompt
        return if referral_prompt_quiet?

        prompt = Current.account.referral_prompt
        return if prompt.nil? || prompt.finished?

        ::Accounts::ReferralPrompt.reserve(account: Current.account) if prompt.threshold_reached?
      end

      # Never for an impersonation (the shows are the person's), never on the page a save led back to,
      # never on a prefetch or a frame, never next to an approval waiting for a decision.
      def referral_prompt_quiet?
        Current.true_account != Current.account || !Current.account.human? || prefetch? ||
          turbo_frame_request? || flash[:notice].present? || flash[:alert].present? || @ticket.status.review_gate?
      end

      def render_history
        @history = Pagination.call(@ticket.events.reorder(created_at: :desc, id: :desc)
                                           .includes(:actor, :true_actor), page: params[:page], per: params[:per].presence || 50)
        @visible_event_ticket_ids = visible_event_ticket_ids(@history.records)
        # What an edit replaced is audit material, as on the CLI. CYRA-1309
        @show_event_changes = can?("tickets.audit.view", scope: @ticket.project)
        render :history, layout: turbo_frame_request? ? false : "member"
      end

      # CYRA-789 — fra i ticket che le righe «collegato» nominano, quelli che chi guarda può davvero
      # vedere: il collegamento attraversa i progetti di proposito, e il codice ne rivela esistenza e
      # progetto. Il riferimento è l'ID scritto nell'evento, MAI il codice — la chiave di progetto è
      # un'etichetta rinominabile e riassegnabile, e un permesso deciso su quella stringa cambierebbe
      # padrone insieme al nome. Gli eventi scritti prima non portano l'id e restano oscurati.
      # Una pluck sola, dagli eventi già in memoria.
      def visible_event_ticket_ids(events)
        ids = events.filter_map { |event| event.data["ticket_id"].presence if event.action == "linked" }
        return Set.new if ids.empty?

        visible.tickets.where(id: ids.uniq).pluck(:id).to_set
      end

      def load_discussion
        comments = @ticket.comments.includes(:author).with_attached_files.to_a
        events = @ticket.events.chronological.includes(:actor, :true_actor).to_a
        @visible_event_ticket_ids = visible_event_ticket_ids(events)
        @timeline = (comments.map { |comment| [ comment.created_at, :comment, comment ] } +
                     events.map { |event| [ event.created_at, :event, event ] })
                    .sort_by { |created_at, _kind, item| [ created_at, item.id ] }
        @comments_count = comments.size
      end

      def dependency_candidates(ticket)
        return Ticketing::Ticket.none unless can?("tickets.edit", scope: ticket.project)

        excluded = [ ticket.id, *ticket.dependencies.pluck(:blocker_id) ]
        visible.tickets
          .where(project_id: ticket.project_id)
          .where.not(id: excluded)
          .includes(:project)
          .order(number: :desc)
          .limit(DEPENDENCY_CANDIDATES_LIMIT)
      end

      # CYRA-1135 — the pull request the Changes tab reads: the open one, otherwise the newest. It shows source
      # code, so only the organization's own people get it (Membership.internal_actor?): a customer who follows
      # the ticket never sees the tab, nor makes the page ask GitHub.
      def changes_pull_request
        return unless Connections::Membership.internal_actor?(account: Current.account, organization: Current.organization)

        pull_requests = @ticket.github_pull_requests.includes(repository: :installation).order(created_at: :desc)
        pull_requests.state_open.first || pull_requests.first
      end

      # Domande e risposte della sola scheda Domande. Il precarico nomina tutto ciò che la pagina
      # tocca — autore, risposte, autore delle risposte, chi ha ritirato: sotto `strict_loading`
      # un'associazione dimenticata SOLLEVA invece di aggiungere una query per riga.
      def load_questions_tab
        @questions = readable_ticket_questions.chronological
                                       .includes(:author, :closed_by, answers: :author).to_a
      end

      # Le domande DI QUESTO TICKET che chi guarda può leggere (CYRA-848): il cliente vede solo le
      # condivise. Nome diverso dal gemello sulle liste (Scoping#readable_questions) apposta: i due
      # concern finiscono nello stesso controller, e due metodi omonimi si sovrascrivono in silenzio. Una porta sola per l'elenco E per i due contatori — un numero che conta anche le
      # riservate racconta al cliente che esiste qualcosa che non può vedere.
      def readable_ticket_questions
        @ticket.questions.readable_by(Current.account, organization: Current.organization)
      end

      # CYRA-557 — where what was done can be read, for the link of the review notice: the report (never the
      # reason of an earlier rejection, CYRA-389), then the discussion, then the code. Nil = nowhere yet.
      def review_evidence_tab
        return "report" if @ticket.reports.delivered.exists?
        return "discussion" if @comments_count.positive?

        "changes" if @changes_pull_request
      end

      # Ticket con lo STESSO titolo in ALTRI progetti, ancora aperti: un unico guasto visto da più
      # applicazioni. Il confronto è sul titolo esatto, che è quello che rende il caso riconoscibile —
      # un confronto sfumato qui produrrebbe accostamenti che nessuno saprebbe spiegare.
      def same_incident_tickets(ticket)
        return [] if ticket.title.blank?

        visible.tickets.joins(:status)
                               .where.not(project_id: ticket.project_id)
                               .where.not(id: ticket.id)
                               .where(title: ticket.title)
                               .where.not(types_ticket_statuses: { category: Types::TicketStatus.categories[:done] })
                               .includes(:project, :status)
                               .order(:created_at).limit(5).to_a
      end

      # I consigli scritti su questo ticket (CYRA-264). Analisi tecnica E resoconto corrente, perché
      # capita di vedere il lavoro nuovo sia pianificando sia a lavoro finito. Deduplicati: lo stesso
      # consiglio ripetuto nei due campi è una riga sola, non due link che aprono lo stesso ticket.
      def advice_lines_of(ticket)
        sources = [ ticket.technical_analysis, ticket.reports.reorder(version: :desc).limit(1).pick(:body) ]
        sources.compact.flat_map { |text| Ticketing::AdviceLines.call(text: text) }.uniq
      end
    end
  end
end
