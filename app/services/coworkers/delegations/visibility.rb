# frozen_string_literal: true

module Coworkers
  module Delegations
    # Match the saved event, seat and every original grant before paginating. A new seat never inherits old requests.
    module Visibility
      def self.readable(scope)
        scope.where(<<~SQL.squish)
          NOT jsonb_exists(coworkers_plan_branches.terms, 'mandate') OR EXISTS (
            SELECT 1 FROM coworkers_room_events event
            JOIN coworkers_teams team ON team.id = event.team_id
            JOIN chat_messages message ON message.id = event.message_id
            JOIN connections_coworker_memberships seat ON seat.team_id = team.id
            JOIN connections_memberships member ON member.id = seat.membership_id
            JOIN coworkers_devices device ON device.id = event.device_id
            CROSS JOIN LATERAL (SELECT coworkers_plan_branches.terms->'mandate' AS path) saved
            WHERE event.id::text = path->>0 AND event.message_id::text = path->>1
              AND team.id::text = path->>2 AND team.hierarchy_version::text = path->>3 AND seat.id::text = path->>4
              AND member.account_id = coworkers_plan_branches.account_id AND event.account_id = member.account_id
              AND event.organization_id = coworkers_plan_branches.organization_id AND event.device_id = coworkers_plan_branches.device_id
              AND device.revoked_at IS NULL AND event.accepted_at IS NOT NULL AND event.withdrawn_at IS NULL
              AND message.deleted_at IS NULL AND message.author_id = member.account_id
              AND message.coworker_ticket_id = coworkers_plan_branches.ticket_id
              AND message.coworker_project_id = coworkers_plan_branches.project_id
              AND NOT EXISTS (
                SELECT 1 FROM jsonb_array_elements(path->5) AS grants(stamp)
                WHERE NOT EXISTS (
                  SELECT 1 FROM coworkers_puckies puck
                  JOIN connections_puck_projects permission ON permission.puck_id = puck.id
                  WHERE puck.team_id = team.id AND puck.role_enabled AND puck.id::text = stamp->>0
                    AND permission.id::text = stamp->>1 AND puck.lock_version::text = stamp->>2
                    AND permission.team_project_id = message.coworker_link_id
                    AND NOT EXISTS (SELECT 1 FROM coworkers_rules
                                    WHERE puck_id = puck.id AND action = 'start_agent_work' AND decision = 'deny')
                )
              )
          )
        SQL
      end

      def self.replayable?(record)
        proposal = record.proposal
        return false unless Assignments::Preview::CHECKS.include?(proposal&.payload&.fetch("check", nil))
        return true unless proposal.local_plan?

        plan = readable(PlanBranch.where(proposal_id: record.proposal_id, status: "approved")).first
        return false unless plan
        return true unless plan.terms.key?("mandate")

        response = Delegation.find_by(assignment_id: record.id, room_event_id: plan.terms.fetch("mandate").first)
        response&.resumed_at? && response.proof == Assignments::Check.proof(record).as_json
      end

      Row = Data.define(:labels, :status, :id, :proof, :time)

      def self.responses(events)
        return {} if events.empty?

        paths = Delegation.where(room_event_id: events.map(&:id)).preload(:assignment).to_a
        return {} if paths.empty?

        result = paths.to_h { |path| [ path.room_event_id, nil ] }
        index = paths.index_by { |path| path.assignment.proposal_id }
        readable(PlanBranch.where(proposal_id: index.keys)).each do |branch|
          path = index.fetch(branch.proposal_id)
          status = path.assignment.status
          status = "stopping" if status == "reserved" && path.assignment.stop_requested_at
          status = "coordinating" if status == "waiting" && path.offered_until&.future?
          result[path.room_event_id] = Row.new(branch.terms.fetch("delegation"), status, path.id, path.proof, path.resumed_at)
        end
        result
      end
    end
  end
end
