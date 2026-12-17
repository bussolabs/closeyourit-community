# frozen_string_literal: true

module Errors
  # Deletes errors with no events left and not seen for STALE_AFTER (CYRA-1249). Errors linked to a
  # ticket stay, and so do ignored ones: deleting them would bring the error back as new. Daily, after
  # Errors::PruneEventsJob (recurring.yml).
  class PruneStaleGroupsJob < ApplicationJob
    queue_as :batch

    STALE_AFTER = 90.days

    def perform
      Errors::Group.where(last_seen_at: ...STALE_AFTER.ago, ticket_id: nil)
                   .where.not(status: :ignored)
                   .where.not(Errors::Event.where("errors_events.group_id = errors_groups.id").arel.exists)
                   .in_batches { |batch| batch.destroy_all }
    end
  end
end
