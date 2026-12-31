# frozen_string_literal: true

module Cli
  module V1
    # Ticket del progetto: lettura + ciclo di vita. Aprire un ticket è baseline (chi vede il progetto può);
    # Ticketing::CreateTicket ri-verifica la visibilità (R404-TICKET-001) e isola org/scope (anti-BOLA).
    # Mutazioni gated per-azione: update (`tickets.edit`), destroy (`tickets.delete`), scope = progetto del path.
    # La logica vive nei service Ticketing::{Create,Update}Ticket, condivisa col canale Member
    # (`rules/backend-channels.md`): qui solo auth/gate/serializzazione del canale CLI.
    class TicketsController < Cli::V1::BaseController
      include AiEnqueueing

      before_action :set_project!, except: %i[ask lookup]
      before_action :set_ticket, only: %i[show update destroy]
      before_action :set_visible_ticket, only: :lookup
      before_action :reject_mixed_items, only: %i[create update]

      def index
        # includes speculare agli attributi del serializer (status/priority/persone/milestone/platforms):
        # senza, la lista paginata fa N+1 per riga.
        scope = @project.tickets
                        .includes(:status, :priority, :assignee, :reporter, :reviewer, :milestone, :platforms,
                                  :scenarios, :conditions, :acceptance_items)
                        .order(created_at: :desc)
        # Filtro opzionale sul gate agenti (CYRA-184): serve a rispondere a "cosa devo ancora
        # esaminare?" senza scorrere l'intero backlog. Valori fuori enum → ArgumentError gestito
        # come 422 dal base controller, mai una lista silenziosamente vuota.
        if params[:agent_eligibility].present?
          scope = scope.where(agent_eligibility: Array(params[:agent_eligibility]))
        end
        if params[:assignee].present?
          return render_error("R422-TICKET-015", "Only assignee=me is supported", status: :unprocessable_content) unless params[:assignee] == "me"

          scope = scope.where(assignee: Current.account)
        end
        # "Open" means not finished: the status category is anything but done.
        scope = scope.where.not(status_id: ::Types::TicketStatus.category_done.select(:id)) if params[:open] == "true"
        records, meta = paginate(scope)
        # blocked/workable senza N+1: UN Set aggregato per l'intera pagina (mai un blocked? per riga).
        ids = records.map(&:id)
        blocked_ids = Connections::TicketDependency.blocked_ids_among(ids)
        # CYRA-1417 — when each ticket's history last moved: ONE grouped read for the page, never per row.
        last_activity_ats = Ticketing::Event.last_created_at_by_ticket(ids)
        render_ok(TicketSerializer.new(records, params: { blocked_ids:, last_activity_ats: }), meta: meta)
      end

      def show
        # Il dettaglio è il canale d'analisi: espone anche la guidance risolta del progetto (CYRA-74),
        # pre-calcolata qui e passata via params così la serializzazione non fa query extra.
        guidance = ::Guidance::Resolve.call(project: @ticket.project)
        answered = @ticket.questions.readable_by(Current.account, organization: Current.organization)
        previews = ::Ticketing::LinkPreviews::ForTicket.call(ticket: @ticket)
        # CYRA-1420 — the queue filter that holds the ticket, from the same rule the page reads: computed once
        # here, so the list and the create/update answers neither pay for it nor change shape.
        hold = ::Agents::TicketQueues::HoldReason.call(ticket: @ticket)
        render_ok(TicketSerializer.new(@ticket, params: { guidance: guidance, answered_questions: answered,
                                                          link_previews: previews,
                                                          agent_hold_reason: hold }))
      end

      # Lo stesso dettaglio di show, dal solo UUID (CYRA-1277): il link della scheda web non porta il
      # progetto. Un ticket non visibile o di un'altra org è assente, non vietato (vedi set_visible_ticket).
      def lookup = show

      def create
        result = Ticketing::CreateTicket.call(
          organization: Current.organization,
          reporter: Current.account,
          true_actor: Current.account,
          params: ticket_params, origin: :cli,
          # CYRA-1086 — a person typing a ticket names the project owner; a machine does not.
          use_project_owner: Current.account.human?
        )
        if result.ok?
          render_created(TicketSerializer.new(result.value))
        else
          render_error(result.error.code, result.error.message,
                       status: result.error.status, details: result.error.details)
        end
      end

      def update
        return unless require_permission!("tickets.edit", scope: @project)

        result = Ticketing::UpdateTicket.call(
          channel: :cli,
          organization: Current.organization, ticket: @ticket, params: ticket_params,
          actor: Current.account, true_actor: Current.account
        )
        if result.ok?
          render_ok(TicketSerializer.new(@ticket))
        else
          render_error(result.error.code, result.error.message,
                       status: result.error.status, details: result.error.details)
        end
      end

      def destroy
        return unless require_permission!("tickets.delete", scope: @project)

        return render_error("R409-QUEUE-009", @ticket.errors.full_messages.to_sentence, status: :conflict) unless @ticket.destroy

        render_no_content
      end

      # "Chiedi ai ticket" (RAG) dal terminale: gemello CLI di Member::TicketsController#ask_query.
      # CROSS-progetto — è la sola azione del controller senza un progetto nel path — quindi
      # set_project! qui non si applica e lo scope è l'intero perimetro visibile al token.
      #
      # Asincrono come il web: accoda Ai::RunJob e risponde 202 con request_id, che si segue su
      # GET /cli/v1/ai/requests/:id. I project_ids si congelano all'enqueue e il job parte da lì
      # invece di ricalcolarne una di un altro momento — ma è un TETTO, non un lasciapassare
      # (CYRA-812): il job li interseca col perimetro di allora prima di leggere.
      def ask
        question = params[:question].to_s
        if question.strip.blank?
          return render_error("R422-TICKET-005", I18n.t("member.tickets.ask.errors.blank"),
                              status: :unprocessable_content)
        end

        enqueue_ai_request!(kind: "ticket_ask", args: { question: }.merge(ai_scope_args))
      end

      private

      # Anti-BOLA: il ticket si risolve DENTRO @project (già ristretto a visible_projects da set_project!);
      # un ticket di un altro progetto/org → RecordNotFound → R404 (mai 403, mai leak cross-tenant).
      # Accetta UUID o code umano ("DRFL-3") via find_ticket! (Cli::V1::BaseController).
      def set_ticket
        @ticket = find_ticket!(@project, params[:id])
      end

      # Gemello della scheda web (`visible.tickets.find`): lo scope sono i ticket dei progetti visibili al
      # token nella SUA org, mai una ricerca globale poi filtrata. Fuori scope, UUID inesistente o
      # malformato → RecordNotFound → lo stesso R404 parola per parola: la risposta non dice se esiste.
      def set_visible_ticket
        @ticket = visible_tickets.find(params[:id])
      end

      def ticket_params
        permitted = params.permit(:title, :kind, :description, :technical_analysis, :weight, :due_at,
                                  :status_id, :priority_id, :assignee_id, :milestone_id, :parent_id, platform_ids: [],
                                  scenarios_attributes: %i[id title position step_given step_when step_then step_expected _destroy],
                                  conditions_attributes: %i[id text position _destroy],
                                  acceptance_items: %i[code format title text step_given step_when step_then step_expected])
        items = permitted.delete(:acceptance_items)
        return permitted.merge(project_id: @project.id) unless items

        permitted.to_h.merge(Ticketing::AcceptanceItem.nested_attributes_for(@ticket, items), project_id: @project.id)
      end

      # CYRA-1318 — one list or the two old ones, never both: mixing them would say two things about the same items.
      def reject_mixed_items
        return unless params.key?(:acceptance_items) && (params.key?(:scenarios_attributes) || params.key?(:conditions_attributes))

        render_error("R422-TICKET-024", I18n.t("cli.tickets.errors.mixed_items"), status: :unprocessable_content)
      end
    end
  end
end
