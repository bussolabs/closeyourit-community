# frozen_string_literal: true

module Github
  module Webhooks
    # The `workflow_job` event (action completed): saves the outcome of one finished CI job (CYRA-1164).
    # A repeated delivery updates the same row, recognised by the job id GitHub gives each attempt.
    # Skipped jobs never ran and carry no figure, so they are not stored (Github::RecordCiJobRun).
    # CYRA-1427 — the end of a trial release step on staging checks at once the work waiting on that repository.
    class WorkflowJob < Base
      SKIPPED = Github::RecordCiJobRun::SKIPPED

      def call
        return Result.ok(nil) unless value_at(@payload, "action") == "completed"
        return Result.ok(nil) if repository.nil?

        job = object_at(@payload, "workflow_job")
        ci_job = Github::RecordCiJobRun.call(repository:, job:)
        return Result.ok(nil) if ci_job.nil?

        watch_staging(ci_job)
        Result.ok(ci_job)
      end

      private

      def watch_staging(ci_job)
        return unless Agents::Staging::DeployHistory.step?(ci_job.job_name)

        Agents::StagingWatchJob.enqueue_for(repository)
      rescue StandardError => e
        # The periodic round checks them anyway: a failed shortcut never loses the delivery.
        Rails.logger.error("Github::Webhooks::WorkflowJob: staging watch #{e.class}: #{e.message}")
      end
    end
  end
end
