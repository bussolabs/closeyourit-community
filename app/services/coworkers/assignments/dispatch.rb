# frozen_string_literal: true

module Coworkers
  module Assignments
    # Called inside the pairing lock. A page is a hint; admission always rechecks the approved work.
    class Dispatch < ApplicationService
      PAGE = 10
      KEYS = %w[assignment_id version attempt_id].freeze
      OUTCOMES = %w[passed failed].freeze

      def initialize(device:, operation:, input:)
        @device = device
        @organization = device.organization
        @account = device.account
        @operation = operation
        @input = input
      end

      def call
        return Route.conflict unless local_mac?
        return events if @operation == :events
        return Route.conflict unless valid_request?

        if %i[recover stop].include?(@operation)
          return Recovery.call(device: @device, operation: @operation, input: @input)
        end

        record = records.find(@input["assignment_id"])
        return Route.conflict unless record.version == @input["version"]
        return replay(record) if record.status == "delivered"
        return Route.conflict unless @operation == :claim || record.status == "reserved"
        return Route.conflict if @operation == :claim && record.recovery_phase == "after_effect"

        receipt = Claim.call(organization: @organization, account: @account, device: @device,
                             proposal_id: record.proposal_id, ticket_id: record.ticket_id,
                             version: record.version, attempt_id: @input["attempt_id"])
        return receipt if receipt.err?

        # Claim holds the ticket and assignment locks through the caller's transaction.
        Check.new(record.reload, receipt.value).perform(@operation, @input["outcome"], @input["evidence"])
      rescue ActiveRecord::RecordNotFound
        Route.conflict
      end

      private

      def local_mac?
        Rails.env.local? && !Coworkers.remote? && @device.purpose == "mac" && !@device.revoked_at?
      end

      def records
        Assignment.where(check_device_id: @device.id, organization: @organization, account_id: @account.id)
      end

      def uuid?(value) = value.is_a?(String) && Claim::UUID.match?(value)

      def valid_request?
        return false unless %i[claim renew deliver recover stop].include?(@operation)
        return false unless uuid?(@input["assignment_id"]) && uuid?(@input["attempt_id"]) && @input["version"].is_a?(Integer)

        if %i[recover stop].include?(@operation)
          @input.keys.sort == (KEYS + [ "phase" ]).sort && Recovery::PHASES.include?(@input["phase"])
        elsif @operation == :deliver
          (@input.keys - [ "evidence" ]).sort == (KEYS + [ "outcome" ]).sort && OUTCOMES.include?(@input["outcome"])
        else
          @input.keys.sort == KEYS.sort
        end
      end

      def events
        cursor = @input["cursor"]
        # Older clients read bundles only. A Mac that can change files asks for that work by name.
        check = @input.fetch("check", Preview::BUNDLE)
        return Route.conflict unless (@input.keys - %w[cursor check]).empty? && (cursor.nil? || uuid?(cursor))
        return Route.conflict unless Preview::CHECKS.include?(check)

        visible = Authorization::VisibleScope.new(account: @account, organization: @organization)
        runs = Run.where(account: @account, status: "completed", stop_requested: false, proposal_superseded: false)
        checks = Assistant::Proposal.status_confirmed.where("payload ->> 'check' = ?", check)
        pending = records.where(status: "waiting", proposal_id: checks.select(:id), project_id: visible.projects.select(:id), run_id: runs.select(:id),
                                puck_id: visible.coworker_puckies.select(:id))
                         .where("expires_at > ?", Agents::Leases::Clock.current + Claim::MINIMUM_CHECK)
        if cursor.nil? && check == Preview::BUNDLE && (offer = Delegations::Coordinator.offer(@device, pending))
          return Result.ok({ events: [ offer ], cursor: nil })
        end
        delegated = PlanBranch.where("jsonb_exists(terms, 'mandate')").select(:proposal_id)
        pending = pending.where.not(proposal_id: delegated)
        pending = pending.where("id > ?", cursor) if cursor
        rows = pending.order(:id).limit(PAGE + 1).pluck(:id, :version)
        events = rows.first(PAGE).map { |id, version| { assignment_id: id, version: } }
        # A null cursor also catches lower UUIDs committed while the previous page was in flight.
        Result.ok({ events:, cursor: rows.size > PAGE ? events.last[:assignment_id] : nil })
      end

      def replay(record)
        return Route.conflict unless @operation == :deliver && Delegations::Visibility.replayable?(record)

        puck = Puck.find(record.puck_id)
        return Route.conflict unless Access.new(organization: @organization, account: @account, puck:).records.exists?(id: record.id)

        proof = Check.proof(record)
        return Route.conflict unless proof[:outcome] == @input["outcome"] && proof[:attempt_id] == @input["attempt_id"]
        return Route.conflict if record.file_proof ? !record.file_proof.matches?(@input["evidence"]) : @input.key?("evidence")

        Result.ok(proof)
      end
    end
  end
end
