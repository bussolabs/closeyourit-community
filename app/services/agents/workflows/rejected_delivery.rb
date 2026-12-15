# frozen_string_literal: true

module Agents
  module Workflows
    # The same predicate serves direct decisions, selections and review counts. CYRA-1422
    module RejectedDelivery
      ACTION = "review_rejected"
      PHASE = "awaiting_autopilot_approval"

      # Older events only carry the time. A recorded identity must match all three coordinates,
      # even when another attempt delivered the same pull request in the same instant.
      MATCH = <<~SQL.squish.freeze
        ticketing_events.ticket_id = agents_workflows.ticket_id
        AND ticketing_events.action = :action
        AND ticketing_events.created_at >= agents_workflows.candidate_verified_at
        AND ((agents_workflows.review_candidate_id IS NULL AND ticketing_events.data -> 'delivery' IS NULL) OR EXISTS (
          SELECT 1 FROM agents_delivery_candidates candidate
          WHERE candidate.id = agents_workflows.review_candidate_id
            AND candidate.workflow_id = agents_workflows.id
            AND candidate.verified_at <= ticketing_events.created_at
            AND (ticketing_events.data -> 'delivery' IS NULL OR
                 ticketing_events.data -> 'delivery' = jsonb_build_object(
                   'candidate_id', candidate.id, 'head_sha', candidate.head_sha, 'attempt_id', candidate.attempt_id))
        ))
      SQL

      module_function

      def snapshot(workflow)
        candidate = workflow&.review_candidate
        return {} unless candidate&.verified_at && workflow.candidate_verified_at?

        { delivery: { candidate_id: candidate.id, head_sha: candidate.head_sha, attempt_id: candidate.attempt_id } }
      end

      def rejected(rework: false)
        mode = "AND ticketing_events.data ->> 'mode' = 'rework'" if rework
        Agents::Workflow.where("EXISTS (SELECT 1 FROM ticketing_events WHERE #{MATCH} #{mode})", action: ACTION)
      end

      def rejected?(workflow)
        workflow.candidate_verified_at? && rejected.exists?(id: workflow.id)
      end

      def rejected_ids(workflows)
        rejected.where(id: workflows.select(&:candidate_verified_at?).map(&:id)).pluck(:id).to_set
      end

      def awaiting(rework: false)
        rejected(rework:).where(cancelled_at: nil, completed_at: nil, blocked_at: nil, autopilot_approved_at: nil,
                                closer_staging_started_at: nil, closer_production_started_at: nil,
                                closer_staging_completed_at: nil, closer_staging_verified_at: nil, closer_production_completed_at: nil)
                         .where.not(autopilot_completed_at: nil)
      end

      def awaiting_ticket_ids = awaiting.select(:ticket_id)

      def rework_requests
        awaiting(rework: true).where(set_aside_at: nil).where.not(review_candidate_id: nil).where.not(autopilot_started_at: nil)
      end
    end
  end
end
