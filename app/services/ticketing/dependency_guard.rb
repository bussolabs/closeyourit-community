# frozen_string_literal: true

module Ticketing
  # Hard gate of the prerequisites (CYRA-81): a ticket with a prerequisite still open cannot enter an in_progress
  # or done status. ChangeStatus and ApproveReview both go through it, always with the status they resolved.
  #
  # ANTI-RACE: DEVE girare DENTRO la transazione del cambio stato. Prende un SELECT ... FOR UPDATE su
  # ticket + blocker (id ORDINATI: anti-deadlock, stesso ordine di Connections::TicketDependency) e
  # SOLO DOPO rivaluta i prerequisiti — un blocker riaperto tra check e commit aspetta il lock e viene
  # visto non-done, senza finestra. Il lock resta fino al commit del cambio stato che lo racchiude.
  class DependencyGuard < ApplicationService
    # Quanti prerequisiti aperti elencare nel dettaglio dell'errore: gli altri restano nel conteggio
    # totale (open_count). Un elenco lungo non aiuta chi legge e gonfia il payload.
    LIST_LIMIT = 5

    # Category che il gate protegge. L'enum Types::TicketStatus#category ha solo open/in_progress/done:
    # "non-open" è esattamente questi due, ma lo rendiamo esplicito invece di negare open.
    GATED_CATEGORIES = %w[in_progress done].freeze

    def initialize(ticket:, target_category:)
      @ticket = ticket
      @target_category = target_category.to_s
    end

    def call
      return Result.ok(@ticket) unless gated?

      lock_dependency_graph
      check_dependencies
    end

    # Transitions must serialize even when moving between two open columns.
    def for_transition(target_id)
      lock_dependency_graph
      @ticket.reload
      return Result.ok(@ticket) if @ticket.status_id == target_id || !gated?

      check_dependencies
    end

    private

    def gated? = GATED_CATEGORIES.include?(@target_category)

    def check_dependencies
      open_count = @ticket.unmet_dependencies.count
      return Result.ok(@ticket) if open_count.zero?

      Result.err(blocked_error(open_count))
    end

    # SELECT ... FOR UPDATE su ticket + blocker, id ORDINATI: due cambi stato che toccano gli stessi
    # ticket lockano nello stesso ordine (no deadlock) e si serializzano (pattern Connections::
    # TicketDependency). Preso PRIMA di rivalutare i prerequisiti così un blocker riaperto in
    # concorrenza aspetta il commit e viene visto non-done.
    def lock_dependency_graph
      ids = [ @ticket.id ]
      ids += @ticket.blockers.pluck(:id) if gated?
      Ticketing::Ticket.where(id: ids).order(:id).lock.load
    end

    def blocked_error(open_count)
      AppError.new(
        I18n.t("member.tickets.errors.blocked_by_dependencies", count: open_count),
        code: "R422-TICKET-014",
        details: { open_count: open_count, dependencies: open_dependencies }
      )
    end

    # The first LIST_LIMIT open prerequisites in ONE query, the project joined for the code (key-number).
    def open_dependencies
      @ticket.unmet_dependencies
             .joins(blocker: :project)
             .order("ticketing_tickets.number")
             .limit(LIST_LIMIT)
             .pluck("ticketing_tickets.id", "projects.key", "ticketing_tickets.number", "ticketing_tickets.title")
             .map { |id, key, number, title| { id:, code: "#{key}-#{number}", title: } }
    end
  end
end
