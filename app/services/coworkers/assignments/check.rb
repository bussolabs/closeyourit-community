# frozen_string_literal: true

module Coworkers
  module Assignments
    # A bundle check reports an outcome, a file change also reports its evidence. The server supplies identities and times.
    class Check
      def self.proof(record)
        start = record.events.find { |event| event.kind == "reserved" }
        finish = record.events.last
        change = record.file_proof
        proof = { assignment_id: record.id, version: record.version, attempt_id: start.attempt_id,
                  check: change ? Preview::FILES : Preview::BUNDLE, renewals: record.renewals, outcome: finish.reason,
                  started_at: start.created_at.utc.iso8601(6), finished_at: finish.created_at.utc.iso8601(6) }
        change ? proof.merge(change: change.snapshot) : proof
      end

      def initialize(record, receipt)
        @record = record
        @receipt = receipt
        @ticket = Ticketing::Ticket.find(receipt.ticket_id)
        @check = record.proposal.payload.fetch("check")
        @start = record.events.find_by!(kind: "reserved")
        @limit = [ record.expires_at, @start.created_at + Preview::CHECK_LIMIT ].min
      end

      def perform(operation, outcome, evidence = nil)
        now = Agents::Leases::Clock.current
        return Route.conflict unless @receipt.attempt_id == @start.attempt_id && @receipt.expires_at > now && @limit > now
        return finish(now, outcome, evidence) if operation == :deliver

        if operation == :renew
          return Route.conflict if now < @start.created_at + 14.seconds

          renew(now) if !@record.renewed_at || now >= @record.renewed_at + 14.seconds
        end
        remaining = ((@ticket.execution_claim_until - Agents::Leases::Clock.current) * 1000).floor
        return Route.conflict unless remaining.positive?

        lease = { assignment_id: @record.id, version: @record.version, attempt_id: @receipt.attempt_id,
                  check: @check, remaining_ms: remaining, renewals: @record.renewals }
        lease.merge!(project_id: @record.project_id, brief:) if files? && operation != :renew
        Result.ok(lease)
      end

      private

      def files? = @check == Preview::FILES
      def terms = @terms ||= PlanBranch.find_by!(proposal_id: @record.proposal_id).terms

      # The request as approved. No command, absolute path or test comes from the server.
      def brief
        criteria = @ticket.acceptance_items.reorder(:position).map { |item| item.to_payload.values.compact.join("\n") }
        { "objective" => terms.fetch("objective"), "description" => @ticket.description.to_s.first(4000),
          "criteria" => criteria.first(20).map { |text| text.first(1000) },
          "folder" => terms.fetch("folders").first, "writes" => terms.fetch("writes") }
      end

      def renew(now)
        @ticket.update!(execution_claim_until: [ now + Claim::TTL, @limit ].min)
        @record.update!(renewals: @record.renewals + 1, renewed_at: now)
      end

      def finish(now, outcome, evidence)
        return Route.conflict if @record.renewals.zero? || now < @start.created_at + 15.seconds
        return Route.conflict unless files? || evidence.nil?

        if files?
          change = FileProof.build_from(evidence, writes: terms.fetch("writes"), outcome:)
          return Route.conflict unless change

          @record.file_proof = change
        end
        @record.update!(status: "delivered")
        @record.events.create!(position: 3, kind: "delivered", reason: outcome, created_at: now)
        @ticket.update!(execution_claim_id: nil, execution_claim_until: nil)
        proof = self.class.proof(@record)
        Delegations::Transfer.resume!(@record, proof, now)
        Result.ok(proof)
      end
    end
  end
end
