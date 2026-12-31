# frozen_string_literal: true

module Coworkers
  module Assignments
    class Cancel < ApplicationService
      def initialize(organization:, account:, puck:, id:)
        @access = Access.new(organization:, account:, puck:)
        @organization = organization
        @id = id
      end

      def call
        Assignment.transaction do
          record = @access.records.find(@id)
          next Result.ok(record) if record.status == "cancelled"

          project = @organization.projects.lock("FOR SHARE").find(record.project_id)
          ticket = project.tickets.lock.find(record.ticket_id)
          assignment = @access.records.lock.find(@id)
          next Result.ok(assignment) if assignment.status == "cancelled"
          next Route.conflict unless cancellable?(ticket, assignment)

          # The route stays exclusive. A new decision is required to send this ticket elsewhere.
          Ledger.transition(assignment, "cancelled", reason: "withdrawn")
          Result.ok(assignment)
        end
      rescue ActiveRecord::RecordNotFound
        Result.err(AppError.new("Assignment not found", code: "R404-COWORKERS-004", status: :not_found))
      end

      private

      def cancellable?(ticket, assignment)
        assignment.waiting? && ticket.execution_claim_id.nil? && ticket.execution_destination == "puckies" &&
          ticket.execution_version == assignment.version && ticket.execution_proposal_id == assignment.proposal_id
      end
    end
  end
end
