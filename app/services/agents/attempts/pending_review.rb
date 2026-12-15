# frozen_string_literal: true

module Agents
  module Attempts
    # Keep an unapproved proposal with the interrupted attempt so another machine can review it.
    module PendingReview
      module_function

      def validate(attempt, packet, fault)
        return unless fault.in?(Agents::Attempt::TECHNICAL_REVIEW_FAULTS) && packet.is_a?(Hash)
        return unless packet["head_sha"].is_a?(String) && packet["head_sha"].match?(/\A[0-9a-f]{40}\z/)
        return unless packet.to_json.bytesize <= 128.kilobytes

        workflow = attempt.workflow
        return unless workflow.approved_at && workflow.frozen_plan_id
        return unless packet["plan_version"] == workflow.frozen_plan.version
        return unless packet["snapshot_digest"].present? && packet["snapshot_digest"] == workflow.ticket_snapshot_digest
        return unless DeliveryContract.new(attempt:, payload: packet).resumable_proposal?

        packet.slice("head_sha", "result", "plan_version", "snapshot_digest")
      end

      def for_workflow(workflow)
        last = workflow.attempts.where(phase: "autopilot").where.not(status: :running).order(:created_at, :id).last
        return unless last&.status_failed? && last.finished_at && last.finished_at >= 7.days.ago
        return unless last.result.is_a?(Hash)

        validate(last, last.result["pending_review"], last.review_fault)
      end
    end
  end
end
