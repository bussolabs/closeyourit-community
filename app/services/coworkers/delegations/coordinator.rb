# frozen_string_literal: true

module Coworkers
  module Delegations
    # Acquire the same admission locks as the claim. The lead plans the handoff but never starts a Mac attempt.
    class Coordinator < Assignments::Claim
      def self.offer(device, pending)
        eligible = Delegation.where(assignment_id: pending.select(:id))
        now = Agents::Leases::Clock.current
        current = eligible.where("offered_until > ?", now).first
        # An unanswered offer must leave time for ordinary work before trying the same route again.
        candidate = current || eligible.where("offered_until IS NULL OR offered_until <= ?", now - TTL).order(:updated_at, :id).first
        return unless candidate

        record = candidate.assignment
        result = call(device:, account: device.account, organization: device.organization, version: record.version,
                      proposal_id: record.proposal_id, ticket_id: record.ticket_id, attempt_id: candidate.id)
        return { assignment_id: record.id, version: record.version } if result.ok?

        # Rotate a stale mandate to the back. A failed authorization must never hold up the whole queue.
        candidate.touch unless current
        nil
      end

      private

      def reserve(ticket, assignment, deadline)
        offer = Delegation.lock.find_by!(id: @attempt_id, assignment_id: assignment.id)
        now = Agents::Leases::Clock.current
        return Assignments::Route.conflict if ticket.execution_claim_id? || !assignment.waiting? || deadline <= now + MINIMUM_CHECK
        return Result.ok(offer) if offer.offered_until && offer.offered_until > now
        return Assignments::Route.conflict unless Limits.available?(@organization, "task") && Budget.allows?(@organization, assignment.token_limit)

        offer.update!(started_at: offer.started_at || now, offered_at: now, offered_until: [ deadline, now + TTL ].min,
                      offers: offer.offers + 1)
        Result.ok(offer)
      end
    end
  end
end
