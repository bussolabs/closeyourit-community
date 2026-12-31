# frozen_string_literal: true

module Coworkers
  module Plans
    class Decide < Operation
      STATES = { "approve" => "approved", "reject" => "rejected", "revise" => "revision_requested", "revoke" => "revoked" }.freeze

      private

      def perform
        @decision, @source, plans = @options.values_at(:decision, :source, :plans)
        reject(:invalid) unless STATES.key?(@decision) && %w[web mac].include?(@source)
        @selection = selection(plans)
        items = records.where(id: @selection.keys).order(:ticket_id).lock.to_a
        reject(:missing) unless items.length == plans.length
        reject(:invalid) unless items.map(&:run_id).uniq.one?

        # Preserve the proposal -> project -> ticket lock order used by a Mac claim.
        @proposals = Assistant::Proposal.where(id: items.map(&:proposal_id), account: @account, organization: @organization)
                                        .order(:id).lock.index_by(&:id)
        reject(:stale) unless @proposals.size == items.size
        items.each { |item| decide(item) }
        assignments = Assignment.where(proposal_id: @proposals.keys).pluck(:proposal_id, :id).to_h
        results = items.index_by(&:id).transform_values do |branch|
          { id: branch.id, version: branch.version, status: branch.status, assignment_id: assignments[branch.proposal_id] }
        end
        { decision: @decision, results: @selection.keys.map { |id| results.fetch(id) } }
      end

      def selection(plans)
        reject(:invalid) unless plans.is_a?(Array) && plans.length.between?(1, SIZE) && plans.all? { |p| valid_reference?(p) }
        entries = plans.index_by { |p| p.fetch("id") }
        reject(:invalid) unless entries.size == plans.size
        entries
      end

      def valid_reference?(plan)
        plan.is_a?(Hash) && plan.keys.sort == %w[digest id version] && uuid?(plan["id"]) &&
          plan["version"].is_a?(Integer) && plan["version"].positive? &&
          plan["digest"].is_a?(String) && plan["digest"].match?(/\A[a-f0-9]{64}\z/)
      end

      def decide(branch)
        submitted = @selection.fetch(branch.id)
        reject(:stale) unless submitted["version"] == branch.version && submitted["digest"] == branch.fingerprint
        reject(:stale) if branch.status == "superseded"

        proposal = @proposals.fetch(branch.proposal_id)
        if @decision == "revoke"
          revoke(branch)
        else
          reject(:conflict) unless branch.status == "pending"
          reject(:stale) unless proposal.status_pending? && branch.expires_at > Agents::Leases::Clock.current
          branch.update!(status: STATES.fetch(@decision), decided_at: Agents::Leases::Clock.current, decision_source: @source)
          if @decision == "approve"
            reject(:stale) unless proposal.payload["plan_id"] == branch.id && proposal.payload["plan_digest"] == branch.fingerprint
            result = Assignments::Approve.call(account: @account, organization: @organization,
                                                 receipt: Assignments::Preview.receipt(proposal))
            reject(:stale) if result.err?
            bind_delegation(branch) if branch.terms.key?("mandate")
          else
            proposal.update!(status: :discarded)
          end
        end
      end

      def bind_delegation(branch)
        event_id, _, team_id, _, _, roles = branch.terms.fetch("mandate")
        entry = Assignment.find_by!(proposal_id: branch.proposal_id)
        Delegation.create!(assignment: entry, room_event_id: event_id, team_id:, leader_id: roles.first.first, puck_id: roles.last.first)
      end

      def revoke(branch)
        reject(:conflict) unless branch.status == "approved"

        entry = Assignment.find_by(proposal_id: branch.proposal_id)
        reject(:conflict) unless entry && entry.check_device_id == @device.id
        result = Assignments::RequestStop.call(account: @account, organization: @organization,
                                                assignment_id: entry.id, version: entry.version,
                                                attempt_id: entry.events.find_by(kind: "reserved")&.attempt_id)
        reject(:conflict) if result.err?

        branch.update!(status: "revoked", revoked_at: Agents::Leases::Clock.current, revocation_source: @source)
      end
    end
  end
end
