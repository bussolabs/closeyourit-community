# frozen_string_literal: true

module Ticketing
  # Recupero automatico dei PARERI di eleggibilità mai prodotti (CYRA-847).
  #
  # Gemello di Ticketing::BackfillEmbeddingsJob e nato per la stessa ragione (CYRA-232): senza questo
  # giro, un ticket la cui valutazione è fallita durante un guasto del server AI resta senza parere
  # PER SEMPRE. `R502-LLM-002` è classificato definitivo (TransientFailure::DEFINITIVE_CODES), quindi
  # EvaluateAgentEligibilityJob non ritenta nemmeno una volta; il gate è fail-closed e la decisione
  # resta `pending`, cioè già esclusa dalla coda degli agenti. L'unico rimedio era il rake
  # `agent_eligibility:backfill` lanciato a mano, quando qualcuno se ne accorgeva: in cinque settimane
  # è successo 2.372 volte (error group CYRA 6c7308dc).
  #
  # Idempotente come il gemello degli embedding: accoda solo i ticket la cui valutazione è stale, e il
  # job a valle ri-controlla la guardia sul checksum prima di spendere una chiamata al modello.
  #
  # PERIMETRO STRETTO, e non è un dettaglio: qui entrano solo i ticket SENZA PARERE
  # (`agent_eligibility_advice` = unknown), cioè esattamente la finestra di guasto. Un parere che
  # esiste ma è vecchio non rende invisibile niente — il ticket si vede e una persona può decidere —
  # e includerlo qui farebbe passare da questo giro anche la rivalutazione dell'intero parco dopo un
  # bump di AgentEligibilityText::PROMPT_VERSION, cioè una chiamata al modello per ogni ticket già
  # valutato. Quella resta una scelta deliberata, e il suo strumento è il rake.
  class RecoverAgentEligibilityJob < ApplicationJob
    queue_as :batch

    def perform
      decide_waiting_advice
      total = 0
      recoverable.find_each.chain(withdrawn_in_progress.find_each).each do |ticket|
        # La staleness si legge in Ruby perché il checksum è uno SHA calcolato lato app, non
        # filtrabile in SQL. Il predicato salta da sé le decisioni umane (sticky).
        next unless ticket.agent_eligibility_stale?
        next unless Ai::WorkItem.enqueue_allowed?(Ticketing::EvaluateAgentEligibilityJob.new(ticket_id: ticket.id))

        # CADENZATO come il backfill a mano: al primo backfill reale 169 job partiti insieme hanno
        # saturato il rate limit del fornitore in pochi secondi. Il tetto per giro tiene la punta
        # bassa, la cadenza la spalma sui minuti.
        wait = (total / Ticketing::Constants::AGENT_ELIGIBILITY_BACKFILL_PER_MINUTE).minutes
        Ticketing::EvaluateAgentEligibilityJob.set(wait: wait).perform_later(ticket_id: ticket.id)
        total += 1
        break if total >= Ticketing::Constants::AGENT_ELIGIBILITY_RECOVERY_PER_RUN
      end

      return if total.zero?

      Rails.logger.info("[agent-eligibility] recupero: riaccodata la valutazione di #{total} ticket senza parere")
    end

    private

    # CYRA-1197, CYRA-1219 — open team tickets whose favourable advice is in but whose decision still waits: on
    # projects with the automatic go-ahead on, the same rule as right after the advice applies
    # (Ticketing::AutoDecideAgentEligibility), so the backlog does not wait for a person.
    def decide_waiting_advice
      waiting = Ticketing::Ticket.joins(:status, :project)
                                 .where(agent_eligibility: :pending, agent_eligibility_source: :automatic)
                                 .where(origin: Ticketing::Ticket::TEAM_ORIGINS)
                                 .where(projects: { auto_go_ahead_enabled: true })
      # CYRA-1458: on the short route a negative advice may also let the ticket in; the decision reads its risks.
      waiting = waiting.where(agent_eligibility_advice: :allowed).or(
        waiting.where(agent_eligibility_advice: :blocked)
               .where("projects.preferences->>'fast_lane' = ?", Agents::Plans::CodeFirst::MODE)
      )
      # CYRA-1414: a fresh assessment and its decision are separate writes. A release can be left between them.
      deliveries = waiting.where(types_ticket_statuses: { category: Types::TicketStatus.categories.fetch("in_progress") })
                          .where(id: Agents::Workflow.closing.where(blocked_at: nil).select(:ticket_id))
      waiting.where(types_ticket_statuses: { category: Types::TicketStatus.categories.fetch("open") })
             .or(deliveries)
             .find_each { |ticket| Ticketing::AutoDecideAgentEligibility.call(ticket:) }
    end

    # CYRA-1397 — a change took the go-ahead back while the work was under way. Nothing else asks for a new
    # advice once the ticket left Open, so without this it stays out of the queue for ever. Narrow on purpose:
    # an advice the change made old that could let the ticket in, never the whole stale backlog (see #recoverable).
    # CYRA-1477 — on the short route a negative advice can let it in too, as in #decide_waiting_advice.
    def withdrawn_in_progress
      tickets = Ticketing::Ticket
        .joins(:status, :project)
        .includes(:scenarios, :conditions, comments: :author)
        .with_attached_files
        .where(types_ticket_statuses: { category: Types::TicketStatus.categories.fetch("in_progress") })
        .where(agent_eligibility: :pending, agent_eligibility_source: :automatic)
      tickets.where(agent_eligibility_advice: :allowed).or(
        tickets.where(agent_eligibility_advice: :blocked)
               .where("projects.preferences->>'fast_lane' = ?", Agents::Plans::CodeFirst::MODE)
      )
    end

    # Solo i ticket APERTI: quelli in lavorazione hanno già qualcuno addosso, i chiusi non entrano
    # comunque nella coda degli agenti. Stessa scelta (e stesse ragioni) del default del rake.
    # Il preload copre tutto ciò che entra nel checksum: senza, è un N+1 sull'intero backlog aperto.
    def recoverable
      tickets = Ticketing::Ticket.joins(:status)
                                 .includes(:scenarios, :conditions, comments: :author)
                                 .with_attached_files
                                 .where(types_ticket_statuses: { category: Types::TicketStatus.categories.fetch("open") })
                                 .where(agent_eligibility_source: :automatic)
      tickets.where(agent_eligibility_advice: :unknown).or(
        tickets.where(agent_eligibility: :pending, agent_eligibility_advice: :allowed, id: active_proposals)
      )
    end

    # CYRA-1416: opening a proposal can invalidate the assessment before the ticket leaves Open.
    def active_proposals
      Agents::Workflow.where(blocked_at: nil, cancelled_at: nil, completed_at: nil, set_aside_at: nil)
                      .where.not(autopilot_started_at: nil, approved_at: nil)
                      .where(ticket_id: ::Github::PullRequest.state_open.select(:ticket_id))
                      .select(:ticket_id)
    end
  end
end
