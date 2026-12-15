# frozen_string_literal: true

module Agents
  module Attempts
    module Effects
      # closer_staging consegnato: sblocca closer_production (closer_staging_completed_at). Il ticket
      # resta nell'in_progress dove l'approvazione autopilot l'ha lasciato (la coda può ancora pescarlo).
      class CloserStaging < Base
        # CYRA-620 — la prova che il codice approvato è atterrato si va a guardare subito dopo il
        # commit, non dentro la transazione: dentro terrebbe righe bloccate per la durata di due
        # chiamate a GitHub.
        def after_commit
          Agents::StagingProofJob.perform_later(attempt.workflow_id)
        end

        attr_reader :staging_rework_source

        private

        def apply!
          return rework_from_conflict! if result_state == "blocked" && failure_category == "merge_conflict"
          return block_from_agent! if result_state == "blocked"
          # CYRA-1379 — «already in production» publishes no tag: the step is done, the check after the commit
          # reads the stable tag (Staging::AlreadyInProduction).
          return unless result_state.in?([ "staging-released", Agents::Staging::AlreadyInProduction::STATE ])

          workflow.update!(closer_staging_completed_at: Time.current)
        end

        def failure_category = @payload.dig("result", "failure", "category")

        # CYRA-1069 — main moved and the approved branch no longer merges: the autopilot brings main in,
        # and the new head goes back to a person's review like any other delivery.
        def rework_from_conflict!
          if (previous = previous_code_objection)
            @staging_rework_source = previous.id
            return workflow.update!(**Agents::Workflow.approved_work_rework)
          end

          # CYRA-1097 — an already merged pull request has nothing left to merge: redoing it rebuilds merged code.
          return block!(already_merged_reason) if approved_pull_request_merged?

          workflow.update!(**Agents::Workflow.autopilot_rework)
        end

        def previous_code_objection
          return unless workflow.autopilot_approved_at?

          previous = workflow.attempts.where(phase: "closer_staging").where.not(id: attempt.id)
                             .where(created_at: workflow.autopilot_approved_at..).order(:created_at).last
          return unless previous&.status_review_failed? && previous.review.is_a?(Hash) && previous.result.is_a?(Hash)

          stored = { "review" => previous.review, "result" => previous.result }
          previous if DeliveryContract.new(attempt: previous, payload: stored).prior_staging_objection?
        end

        def approved_pull_request_merged?
          candidate = workflow.review_candidate
          return false if candidate&.repository_id.nil?

          Github::PullRequest.state_merged.exists?(repository_id: candidate.repository_id, number: candidate.number)
        end

        def already_merged_reason
          I18n.t("agents.closer_staging.already_merged", number: workflow.review_candidate.number)
        end
      end
    end
  end
end
