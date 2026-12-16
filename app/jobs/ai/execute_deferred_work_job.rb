# frozen_string_literal: true

module Ai
  # Run on the original job's lane. Replays and competing sweepers lock the same durable payload;
  # a worker crash rolls its state back, leaving it recoverable. CYRA-1281
  class ExecuteDeferredWorkJob < ApplicationJob
    def perform(work_item_id:)
      failure = nil
      WorkItem.transaction do
        item = WorkItem.where(id: work_item_id, state: %w[retrying deferred], next_attempt_at: ..Time.current).lock.first
        return unless item

        begin
          # Planned outage waiting is not queue latency; retain the durable due time on replay.
          payload = item.payload.merge("scheduled_at" => item.next_attempt_at.iso8601(6))
          ActiveJob::Base.execute(payload)
        rescue StandardError => error
          failure = error
        end
      end
      raise failure if failure
    end
  end
end
