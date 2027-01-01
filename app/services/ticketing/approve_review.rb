# frozen_string_literal: true

module Ticketing
  # Approva la review di un ticket: dal suo status review-gate lo porta sul primo status done
  # (per position, seed: Resolved). Emette l'evento `review_approved` (label prima→dopo) e
  # broadcasta come un cambio stato. Nessun messaggio: l'approvazione è un fatto secco — il
  # rifiuto (RejectReview) è quello che richiede un motivo. Result pattern.
  class ApproveReview < ApplicationService
    include StatusBroadcasts
    include ConcludedGuard

    # `broadcast_dependents: false` quando l'approvazione è una di tante nella stessa richiesta
    # (Home::Approvals::BulkApprove): il refresh delle board dei dependents lo fa il chiamante sul lotto
    # intero con UNA query, invece di una per ticket dentro il loop. Vedi StatusBroadcasts.
    # `target_status:` lets BulkApprove read the destination once for the whole selection. CYRA-1048
    def initialize(organization:, ticket:, actor: nil, true_actor: nil, broadcast_dependents: true, target_status: nil)
      @organization = organization
      @ticket = ticket
      @actor = actor
      @true_actor = true_actor
      @broadcast_dependents = broadcast_dependents
      @target_status = target_status
    end

    # Destinazione per semantica (category done), MAI per code hardcoded (lookup per-org).
    def self.target_status_for(organization)
      organization.ticket_statuses.active.category_done.ordered.first
    end

    def call
      # Only a person approves: the permission to edit tickets is not enough, because machines have it too.
      # It is asked here and not in the controllers, so every page and command goes through it, and an unknown
      # actor is refused like a machine. CYRA-611
      return not_a_person unless @actor.is_a?(Accounts::Account) && @actor.human?
      return concluded_ticket if concluded_ticket?
      return not_in_review unless in_review?

      target = target_status
      if target.nil?
        return Result.err(AppError.new(I18n.t("member.tickets.errors.no_target_status"), code: "R422-TICKET-008"))
      end

      event = nil
      ApplicationRecord.transaction do
        # Locks the ticket with its prerequisites: one reopened meanwhile keeps it in review. CYRA-81
        guard = Ticketing::DependencyGuard.call(ticket: @ticket, target_category: target.category)
        return guard if guard.err?

        # Read again under the lock: two people never decide twice on the same review. CYRA-1512
        @ticket.reload
        return concluded_ticket if concluded_ticket?
        return not_in_review unless in_review?

        from_status = @ticket.status
        @ticket.update!(status: target)
        event = RecordActivity.call(ticket: @ticket, actor: @actor, true_actor: @true_actor,
                                    action: "review_approved",
                                    data: { status: { from: from_status.label, to: target.label } })
      end

      Ticketing::NotifyJob.perform_later(event_id: event.id)
      broadcast_status_change(ticket: @ticket, dependents: @broadcast_dependents)
      # A linked issue closes or reopens, and its board card moves (CYRA-1055).
      ::Github::Issues::Outbound.ticket_changed(@ticket)
      Result.ok(@ticket)
    end

    private

    def in_review? = @ticket.status&.review_gate?

    def not_in_review
      Result.err(AppError.new(I18n.t("member.tickets.errors.not_in_review"), code: "R422-TICKET-006"))
    end

    # Il messaggio nomina l'identità che sta chiamando: senza, chi si è collegato alla macchina e sta
    # usando la sua identità invece della propria vede un rifiuto e non capisce cosa rifare.
    def not_a_person
      Result.err(AppError.new(I18n.t("member.tickets.errors.approval_needs_a_person",
                                     account: @actor.respond_to?(:handle) ? @actor.handle : "-"),
                              code: "R403-TICKET-021", status: :forbidden))
    end

    def target_status
      @target_status || self.class.target_status_for(@organization)
    end
  end
end
