# frozen_string_literal: true

module AiOutageRetry
  extend ActiveSupport::Concern

  included do
    attr_accessor :ai_work_item
    before_enqueue { throw(:abort) unless Ai::WorkItem.enqueue_allowed?(self) }
    around_perform { |_job, block| isolate_database_errors(&block) }
  end

  def perform_now
    deserialize_arguments_if_needed
    # A replay can run inside another job. Health checks are platform-wide, while data
    # jobs select their own tenant. Restore the caller even on errors or deferred retries.
    Current.set(organization: nil) { Ai::WorkItem.run(self) { super } }
  rescue ActiveJob::DeserializationError
    super
  end

  def retry_job(options = {})
    ai_work_item&.update!(state: "retrying", payload: serialize, dispatched_at: nil,
                          next_attempt_at: Time.current + options.fetch(:wait, 0).to_f.seconds + 1.hour)
    super
  end

  private

  # CYRA-1474 — a database error aborts the transaction the work item holds open, and saving the retry in it
  # fails too: only that error rolls back to here, any other keeps what the job wrote.
  def isolate_database_errors
    failure = nil
    ApplicationRecord.transaction(requires_new: true) do
      yield
    rescue ActiveRecord::StatementInvalid
      raise
    rescue StandardError => error
      failure = error
    end
    raise failure if failure
  end
end
