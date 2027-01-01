# frozen_string_literal: true

module Github
  module Webhooks
    # The `workflow_job` event (action completed): saves the outcome of one finished CI job (CYRA-1164).
    # A repeated delivery updates the same row, recognised by the job id GitHub gives each attempt.
    # Skipped jobs never ran and carry no figure, so they are not stored (Github::RecordCiJobRun).
    class WorkflowJob < Base
      SKIPPED = Github::RecordCiJobRun::SKIPPED

      def call
        return Result.ok(nil) unless value_at(@payload, "action") == "completed"
        return Result.ok(nil) if repository.nil?

        job = object_at(@payload, "workflow_job")
        Result.ok(Github::RecordCiJobRun.call(repository:, job:))
      end
    end
  end
end
