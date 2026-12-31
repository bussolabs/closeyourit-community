# frozen_string_literal: true

module Coworkers
  module Assignments
    # The authenticated transport supplies the locked device. Generic assignments have no device binding.
    class Claim < ApplicationService
      TTL = 45.seconds
      # Two reads span 16 seconds. Allow a bounded margin for local transport and scheduling.
      MINIMUM_CHECK = 20.seconds
      Expired = Class.new(StandardError)
      Receipt = Data.define(:ticket_id, :version, :attempt_id, :expires_at)
      UUID = /\A[0-9a-f]{8}-(?:[0-9a-f]{4}-){3}[0-9a-f]{12}\z/

      def initialize(organization:, account:, ticket_id:, proposal_id:, version:, attempt_id:, device: nil)
        @device = device
        @organization = organization
        @account = account
        @ticket_id = ticket_id
        @proposal_id = proposal_id
        @version = version
        @attempt_id = attempt_id
      end

      def call
        return Route.conflict unless @attempt_id.is_a?(String) && UUID.match?(@attempt_id)

        ApplicationRecord.transaction(requires_new: true) do
          proposal = Assistant::Proposal.lock.find_by!(id: @proposal_id, organization: @organization, account: @account)
          next Route.conflict unless proposal.status_confirmed? && proposal.payload["destination"] == "puckies"

          Limits.lock_admission
          project = @organization.projects.lock("FOR SHARE").find(proposal.payload["project_id"])
          ticket = project.tickets.lock.find(@ticket_id)
          next Route.conflict unless matches?(ticket, proposal)

          route = Route.new(proposal:, account: @account, organization: @organization)
          next Route.conflict unless route.valid?(ticket, @version - 1)

          assignment = Assignment.open_work.lock.find_by(ticket_id: ticket.id)
          next Route.conflict unless assignment&.matches?(ticket, proposal)
          next Route.conflict unless bound?(assignment, proposal)
          next Route.conflict if assignment.stop_requested_at || assignment.recovery_phase == "uncertain"
          next Route.conflict if assignment.token_limit < Limits.tokens("task") ||
                                 assignment.runtime_seconds < Limits.deadline("task").to_i

          reserve(ticket, assignment, [ route.expires_at, assignment.expires_at ].min)
        end
      rescue Expired, ActiveRecord::RecordNotFound, ActiveRecord::RecordNotUnique
        Route.conflict
      end

      private

      def bound?(assignment, proposal)
        return false if @device && !Preview::CHECKS.include?(proposal.payload["check"])
        return false if @device && !Delegations::Transfer.bound?(assignment, proposal, @attempt_id)

        assignment.check_device_id == @device&.id && proposal.payload["check_device_id"] == @device&.id
      end

      def matches?(ticket, proposal)
        ticket.execution_version.eql?(@version) && ticket.execution_destination == "puckies" &&
          ticket.execution_proposal_id == proposal.id && proposal.result_id == ticket.id
      end

      def reserve(ticket, assignment, deadline)
        unless ticket.execution_claim_id?
          return Route.conflict unless assignment.waiting?
          Delegations::Transfer.suspend!(assignment, @attempt_id) if @device
          # A refusal after suspending the lead must roll the entire transfer back.
          raise Expired unless Limits.available?(@organization, "task")
          raise Expired unless Budget.allows?(@organization, Limits.tokens("task"))

          now = Agents::Leases::Clock.current
          raise Expired if deadline <= now
          raise Expired if @device && deadline <= now + MINIMUM_CHECK

          ticket.update!(execution_claim_id: @attempt_id, execution_claim_until: [ deadline, now + TTL ].min)
          Ledger.transition(assignment, "reserved", attempt_id: @attempt_id, expires_at: ticket.execution_claim_until, created_at: now)
        end
        # Expiration never transfers ownership. The previous effect has to be reconciled first.
        return Route.conflict unless assignment.status == "reserved" && ticket.execution_claim_id == @attempt_id
        raise Expired if ticket.execution_claim_until <= Agents::Leases::Clock.current

        Result.ok(Receipt.new(ticket.id, @version, @attempt_id, ticket.execution_claim_until))
      end
    end
  end
end
