# frozen_string_literal: true

module Coworkers
  module Delegations
    # All transitions run under the device, admission, ticket and assignment locks held by Claim.
    module Transfer
      def self.bound?(assignment, proposal, attempt)
        return true unless proposal.local_plan?

        identity = PlanBranch.find_by!(proposal_id: proposal.id).terms["mandate"]
        row = Delegation.lock.find_by(assignment_id: assignment.id)
        return row.nil? unless identity
        return false unless row && row.room_event_id == identity.first && row.team_id == identity[2]
        return false unless row.leader_id == identity.last.first.first && row.puck_id == identity.last.last.first

        assignment.waiting? ? row.attempt_id.nil? : row.attempt_id == attempt
      end

      def self.suspend!(assignment, attempt_id)
        offer = Delegation.lock.find_by(assignment_id: assignment.id)
        return unless offer

        now = Agents::Leases::Clock.current
        raise Assignments::Claim::Expired unless offer.offered_until && offer.offered_until > now && !offer.delegated_at

        offer.update!(delegated_at: now, attempt_id:)
      end

      def self.resume!(assignment, proof, now)
        offer = Delegation.lock.find_by(assignment_id: assignment.id)
        return unless offer

        raise ActiveRecord::RecordInvalid, offer if offer.resumed_at || offer.attempt_id != proof[:attempt_id]

        # The response belongs to the existing team message. Never create an unrelated chat or run.
        offer.update!(proof:, resumed_at: now)
      end
    end
  end
end
