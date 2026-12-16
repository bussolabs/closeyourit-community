# frozen_string_literal: true

module Ai
  # Primary-database ownership survives queue pruning and process restarts. Deferred payloads are
  # executed under the same row lock as ordinary jobs; recoveries cannot multiply them. CYRA-1281
  class WorkItem < ApplicationRecord
    AUTH_CODES = %w[R502-LLM-002 R502-AI-002].freeze

    def self.identity_for(job)
      Digest::SHA256.hexdigest([ job.class.name, ActiveJob::Arguments.serialize(job.arguments).to_json ].join(":"))
    end

    def self.enqueue_allowed?(job)
      item = find_by(identity: identity_for(job))
      item.nil? || item.state == "completed" || (item.job_id == job.job_id && item.state != "blocked")
    end

    def self.run(job)
      item = create_or_find_by!(identity: identity_for(job)) { |row| row.job_id = job.job_id }
      failure = nil
      value = nil
      item.with_lock do
        return if item.state == "blocked"
        return if item.job_id != job.job_id && item.state != "completed"
        # A retry cannot start a second generation after a newer run of the same work.
        return if item.state == "completed" && (item.job_id == job.job_id || job.executions.positive?)

        item.update!(job_id: job.job_id, state: "running", next_attempt_at: nil)
        job.ai_work_item = item
        begin
          # Roll back job writes on unexpected errors, but retain the terminal result outside
          # this savepoint. Handled outages keep their durable retry payload.
          value = transaction(requires_new: true) { yield }
          item.update!(state: "completed", payload: {}) if item.state == "running"
        rescue StandardError => error
          item.update!(state: AUTH_CODES.include?(error.try(:code)) ? "blocked" : "completed", payload: {})
          failure = error
        ensure
          job.ai_work_item = nil
        end
      end
      raise failure if failure

      value
    end
  end
end
