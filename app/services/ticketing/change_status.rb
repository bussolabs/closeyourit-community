# frozen_string_literal: true

module Ticketing
  # Cambia lo status di un ticket (inline dalla lista/dettaglio/board). Lo status deve appartenere
  # all'org (anti-BOLA). Result pattern. Dopo il commit broadcasta in tempo reale lo spostamento
  # della card sul board e il badge stato (StatusBroadcasts, condiviso con le review decision).
  class ChangeStatus < ApplicationService
    include StatusBroadcasts

    # `channel:` says where the move comes from (:web, :cli, :webhook, :workflow) and has no default, so a new
    # door always declares itself. Only :workflow makes a difference: it is the system's own move, like a
    # ticket closed together with its goal, and it does not count as closed by a person. CYRA-609, CYRA-1512
    def initialize(organization:, ticket:, status_id:, channel:, actor: nil, true_actor: nil)
      @organization = organization
      @ticket = ticket
      @status_id = status_id
      @channel = channel&.to_sym
      @actor = actor
      @true_actor = true_actor
    end

    def call
      status = @organization.ticket_statuses.find_by(id: @status_id)
      if status.nil?
        return Result.err(AppError.new(I18n.t("member.tickets.errors.invalid_status"), code: "R422-TICKET-003"))
      end
      # No-op: stesso status → nessuna mutazione, nessun evento (niente rumore in timeline), nessun broadcast.
      return Result.ok(@ticket) if status.id == @ticket.status_id

      event = nil
      guard = Result.ok(@ticket)
      ApplicationRecord.transaction do
        guard = DependencyGuard.new(ticket: @ticket, target_category: status.category).for_transition(status.id)
        raise ActiveRecord::Rollback if guard.err?
        next if status.id == @ticket.status_id

        from_status = @ticket.status
        @ticket.update!(status: status)
        count_closing(from_status, status)
        event = RecordActivity.call(ticket: @ticket, actor: @actor, true_actor: @true_actor,
                                    action: "status_changed",
                                    # simplecov:disable status_id è null:false → un ticket persistito ha sempre uno
                                    # status di partenza; l'arm `from_status&.label` nil è irraggiungibile.
                                    data: { status: { from: from_status&.label, to: status.label } })
        # simplecov:enable
      end
      return guard if guard.err?
      return Result.ok(@ticket) unless event

      # Watcher notices and live update wait for the real commit, not only for the one of the transaction above:
      # called inside somebody else's transaction, this service would enqueue a job on an event nobody can see
      # yet and show a status that could still go back. With no transaction open it runs at once. CYRA-675
      ActiveRecord.after_all_transactions_commit do
        Ticketing::NotifyJob.perform_later(event_id: event.id)
        broadcast_status_change(ticket: @ticket)
      end
      # A linked issue closes or reopens, and its board card moves (CYRA-1055).
      ::Github::Issues::Outbound.ticket_changed(@ticket)
      Result.ok(@ticket)
    end

    private

    # CYRA-1162 — a person who brings a ticket to done gets one more on their referral counter. Not the
    # machines, not the system's own moves, not an impersonation; reopening never takes one back.
    def count_closing(from_status, status)
      return unless status.category_done? && !from_status.category_done?
      return if @channel == :workflow
      return unless @actor.is_a?(Accounts::Account) && @actor.human?
      return if @true_actor && @true_actor != @actor

      Accounts::ReferralPrompt.count_closed!(@actor)
    end
  end
end
