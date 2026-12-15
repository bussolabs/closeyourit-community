# frozen_string_literal: true

module Github
  # Saves one finished attempt of a CI job (CYRA-1164). The `workflow_job` webhook and the recovery of the
  # deliveries GitHub never made (CYRA-1427) write the same row: the job id GitHub gives each attempt names it,
  # so a repeated delivery, or a job read again from the API, updates that row instead of adding one.
  # Skipped jobs never ran and carry no figure, so they are not stored. Returns the CI job, or nil.
  class RecordCiJobRun
    SKIPPED = "skipped"

    def self.call(repository:, job:) = new(repository:, job:).call

    def initialize(repository:, job:)
      @repository = repository
      @job = job.is_a?(Hash) ? job : {}
    end

    def call
      attributes = run_attributes
      return if attributes.nil? || attributes[:conclusion] == SKIPPED

      ci_job = @repository.ci_jobs.create_or_find_by!(workflow_name: text("workflow_name").to_s, job_name: text("name"))
      Github::CiJobRun.upsert(attributes.merge(ci_job_id: ci_job.id), unique_by: :github_job_id)
      ci_job
    end

    private

    def run_attributes
      attributes = {
        github_job_id: integer(value("id")),
        run_id: integer(value("run_id")),
        run_attempt: integer(value("run_attempt")) || 1,
        head_sha: text("head_sha"),
        head_branch: text("head_branch"),
        conclusion: text("conclusion"),
        queued_at: time(value("created_at")),
        started_at: time(value("started_at")),
        completed_at: time(value("completed_at"))
      }
      required = attributes.values_at(:github_job_id, :run_id, :head_sha, :conclusion, :completed_at)
      required.all? && text("name") ? attributes : nil
    end

    # A value that is itself a structure is not a value: the payload comes from outside (CYRA-720).
    def value(key)
      found = @job[key]
      found.is_a?(Hash) || found.is_a?(Array) ? nil : found
    end

    def text(key)
      value(key).to_s.strip.truncate(Github::CiJob::NAME_LIMIT).presence
    end

    def integer(found)
      Integer(found, exception: false) if found.is_a?(Integer) || found.is_a?(String)
    end

    def time(found)
      Time.iso8601(found) if found.is_a?(String)
    rescue ArgumentError
      nil
    end
  end
end
