# frozen_string_literal: true

module Coworkers
  module Assignments
    # Called by Dispatch under the paired Mac and session locks. A journal entry can narrow
    # a live reservation, never replace one. Only the original check may resume.
    class Recovery < ApplicationService
      PHASES = %w[before_effect after_effect uncertain].freeze

      def initialize(device:, operation:, input:)
        @device = device
        @organization = device.organization
        @account = device.account
        @operation = operation
        @id, @version, @attempt, @phase = input.values_at("assignment_id", "version", "attempt_id", "phase")
      end

      def call
        return Route.conflict unless %i[recover stop].include?(@operation) && PHASES.include?(@phase)
        return Route.conflict unless @version.is_a?(Integer) && @attempt.is_a?(String) && Claim::UUID.match?(@attempt)

        Assignment.transaction(requires_new: true) do
          Device.macs.live.lock.find_by!(id: @device.id, organization: @organization, account: @account)
          @record = records.find(@id)
          next Route.conflict unless @record.version == @version

          # Claim locks proposal, admission, project, ticket and assignment in that order.
          # Never lock the ticket first and then wait for a competing admission.
          receipt = existing_reservation
          project = @organization.projects.lock("FOR SHARE").find(@record.project_id)
          @ticket = project.tickets.lock.find(@record.ticket_id)
          @record = records.lock.find(@id)
          resolve(receipt)
        end
      rescue ActiveRecord::RecordNotFound
        Route.conflict
      end

      private

      def records
        MacControls.new(account: @account, organization: @organization).records.where(check_device_id: @device.id)
      end

      def existing_reservation
        return unless @operation == :recover && @record.status == "reserved" && !@record.stop_requested_at

        Claim.call(organization: @organization, account: @account, device: @device, proposal_id: @record.proposal_id,
                   ticket_id: @record.ticket_id, version: @version, attempt_id: @attempt)
      end

      def resolve(receipt)
        return waiting if @record.waiting? || @record.status == "cancelled"
        return Route.conflict unless @record.events.find_by(kind: "reserved")&.attempt_id == @attempt
        return terminal if %w[delivered stopped].include?(@record.status)
        return Route.conflict unless reserved?

        phase = reconcile_phase
        return response("review") if phase == "uncertain"
        return stop if @operation == :stop
        return response("stop_requested") if @record.stop_requested_at
        return response("review") unless receipt&.ok?

        check = Check.new(@record, receipt.value).perform(:recover, nil)
        return response("review") if check.err?

        response(phase == "after_effect" ? "deliver" : "resume", **check.value)
      end

      def terminal
        if @record.status == "delivered"
          return Route.conflict unless @phase == "after_effect" && Delegations::Visibility.replayable?(@record)

          response("delivered", proof: Check.proof(@record))
        else
          return Route.conflict unless @phase == @record.recovery_phase

          response("stopped")
        end
      end

      def current_route?
        @ticket.execution_destination == "puckies" && @ticket.execution_version == @version &&
          @ticket.execution_proposal_id == @record.proposal_id
      end

      def reserved?
        @record.status == "reserved" && current_route? && @ticket.execution_claim_id == @attempt
      end

      def waiting
        return Route.conflict unless @phase == "before_effect"
        return response("stopped") if @record.status == "cancelled"
        return Route.conflict unless current_route? && @ticket.execution_claim_id.nil?
        return response("waiting") if @operation == :recover

        # A local stop may have raced the very first claim. Cancel without inventing a reservation.
        Ledger.transition(@record, "cancelled", reason: "withdrawn")
        response("stopped")
      end

      def reconcile_phase
        previous = @record.recovery_phase
        phase = previous == "uncertain" || previous == "after_effect" && @phase == "before_effect" ? "uncertain" : @phase
        @record.update!(recovery_phase: phase) unless phase == previous
        phase
      end

      def stop
        now = Agents::Leases::Clock.current
        @record.update!(status: "stopped", stop_requested_at: @record.stop_requested_at || now)
        @record.events.create!(position: 3, kind: "stopped", reason: @phase, created_at: now)
        @ticket.update!(execution_claim_id: nil, execution_claim_until: nil)
        response("stopped")
      end

      def response(status, **extra)
        Result.ok({ assignment_id: @id, version: @version, attempt_id: @attempt, status: }.merge(extra))
      end
    end
  end
end
