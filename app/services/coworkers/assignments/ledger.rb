# frozen_string_literal: true

module Coworkers
  module Assignments
    # Called under the ticket lock. A route and its event must commit together.
    module Ledger
      def self.replace(ticket, proposal, deadline)
        close_waiting(ticket.id, "superseded", "route_changed")
        return unless ticket.execution_destination == "puckies"

        run = proposal.coworkers_run
        assignment = Assignment.create!(
          ticket_id: ticket.id, project_id: ticket.project_id, organization_id: proposal.organization_id,
          account_id: proposal.account_id, puck_id: run.puck_id, run_id: run.id, proposal_id: proposal.id,
          version: ticket.execution_version, expires_at: deadline, objective: ticket.title, status: "waiting",
          check_device_id: Preview.local?(proposal) ? proposal.payload["check_device_id"] : nil,
          token_limit: Limits.tokens("task"), runtime_seconds: Limits.deadline("task").to_i
        )
        reason = Availability.reason(proposal.organization, proposal.account_id)
        assignment.events.create!(position: 1, kind: "approved", reason:)
      end

      def self.close_waiting(ticket_id, status, reason)
        assignment = Assignment.lock.find_by(ticket_id:, status: "waiting")
        transition(assignment, status, reason:) if assignment
      end

      def self.transition(assignment, status, **details)
        raise ActiveRecord::RecordInvalid, assignment unless assignment.waiting?

        assignment.update!(status:)
        assignment.events.create!(position: 2, kind: status, **details)
      end
    end
  end
end
