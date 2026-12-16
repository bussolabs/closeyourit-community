# frozen_string_literal: true

module AiOutageRetry
  extend ActiveSupport::Concern

  included do
    attr_accessor :ai_work_item
    before_enqueue { throw(:abort) unless Ai::WorkItem.enqueue_allowed?(self) }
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
end
