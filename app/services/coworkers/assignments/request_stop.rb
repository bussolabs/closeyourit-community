# frozen_string_literal: true

module Coworkers
  module Assignments
    # A web request is intent, never proof of process termination. The Mac must acknowledge
    # the exact reservation before that slot and the ticket can be released.
    class RequestStop < ApplicationService
      def initialize(account:, organization:, assignment_id:, version:, attempt_id:)
        @controls = MacControls.new(account:, organization:)
        @account = account
        @organization = organization
        @id = assignment_id
        @version = version
        @attempt = attempt_id
      end

      def call
        return Route.conflict unless @id.is_a?(String) && Claim::UUID.match?(@id)
        return Route.conflict unless @attempt.nil? || @attempt.is_a?(String)

        Assignment.transaction(requires_new: true) do
          record = @controls.records.find(@id)
          Device.macs.live.lock.find_by!(id: record.check_device_id, organization: @organization, account: @account)
          project = @organization.projects.lock("FOR SHARE").find(record.project_id)
          ticket = project.tickets.lock.find(record.ticket_id)
          record = @controls.records.lock.find(@id)
          next Route.conflict unless record.version.to_s == @version.to_s && matches?(record, ticket)

          request(record, ticket)
        end
      rescue ActiveRecord::RecordNotFound
        Result.err(AppError.new("Assignment not found", code: "R404-COWORKERS-004", status: :not_found))
      end

      private

      def matches?(record, ticket)
        ticket.execution_destination == "puckies" && ticket.execution_version == record.version &&
          ticket.execution_proposal_id == record.proposal_id &&
          record.events.find_by(kind: "reserved")&.attempt_id == @attempt.presence
      end

      def request(record, ticket)
        case record.status
        when "waiting"
          return Route.conflict if ticket.execution_claim_id?

          Ledger.transition(record, "cancelled", reason: "withdrawn")
        when "reserved"
          return Route.conflict unless @attempt.present? && ticket.execution_claim_id == @attempt

          record.update!(stop_requested_at: Agents::Leases::Clock.current) unless record.stop_requested_at
        when "cancelled", "stopped"
          # The reply can be lost. Retries acknowledge the original state without another event.
        else
          return Route.conflict
        end
        Result.ok(MacControls.row(record))
      end
    end
  end
end
