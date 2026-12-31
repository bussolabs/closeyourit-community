# frozen_string_literal: true

module Coworkers
  module Assignments
    class Presentation
      def initialize(now: Agents::Leases::Clock.current)
        @now = now
        @capacity = {}
      end

      def summary(record)
        record.slice(:id, :ticket_id, :project_id, :proposal_id, :version, :objective, :status,
                     :token_limit, :runtime_seconds, :expires_at, :created_at).merge(reason: reason(record))
      end

      def detail(record)
        events = record.events.map { |event| event.slice(:id, :position, :kind, :reason, :attempt_id, :expires_at, :created_at) }
        detail = summary(record).merge(events:)
        detail[:proof] = Check.proof(record) if record.status == "delivered"
        if record.status == "reserved" && record.check_device_id
          detail[:renewals] = record.renewals
          detail[:renewed_at] = record.renewed_at
          detail[:current_deadline] = deadline(record)
        end
        detail[:stop_requested_at] = record.stop_requested_at if record.stop_requested_at
        detail[:recovery_phase] = record.recovery_phase if record.recovery_phase
        detail
      end

      private

      def reason(record)
        return wait_reason(record) if record.waiting?

        if record.status == "reserved"
          return "reconciliation_required" if record.recovery_phase == "uncertain"
          return "stop_requested" if record.stop_requested_at
          return "reconciliation_required" if deadline(record) <= @now
        end

        record.events.last.reason
      end

      def deadline(record)
        event = record.events.last
        return event.expires_at unless record.renewed_at

        [ record.renewed_at + Claim::TTL, record.expires_at, event.created_at + Preview::CHECK_LIMIT ].min
      end

      def wait_reason(record)
        return "grant_unavailable" unless record.run && record.proposal&.status_confirmed?
        return "mandate_expired" if record.expires_at <= @now
        return "stopped" if record.run.stop_requested? || record.run.proposal_superseded?

        @capacity[[ record.organization_id, record.account_id ]] ||= Availability.reason(record.organization, record.account_id)
      end
    end
  end
end
