# frozen_string_literal: true

module Ai
  # Reserve dispatches briefly; an interrupted enqueue or a lost queue record becomes eligible
  # again after an hour. The original payload remains in primary until completion. CYRA-1281
  class ResumeDeferredWorkJob < ApplicationJob
    queue_as :maintenance
    limits_concurrency to: 1, key: "periodic", duration: 5.minutes, on_conflict: :discard

    def perform
      WorkItem.where(state: %w[retrying deferred], next_attempt_at: ..Time.current)
              .where("dispatched_at IS NULL OR dispatched_at <= ?", 1.hour.ago)
              .order(:next_attempt_at, :id).limit(100).pluck(:id).each do |id|
        WorkItem.transaction do
          item = WorkItem.where(id: id, state: %w[retrying deferred], next_attempt_at: ..Time.current)
                         .lock("FOR UPDATE SKIP LOCKED").first
          next unless item
          next if item.dispatched_at && item.dispatched_at > 1.hour.ago

          ExecuteDeferredWorkJob.set(queue: item.payload.fetch("queue_name")).perform_later(work_item_id: item.id)
          item.update!(dispatched_at: Time.current)
        end
      end
      OutageReport.deliver_pending
    end
  end
end
