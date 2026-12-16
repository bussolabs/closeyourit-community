# frozen_string_literal: true

module Wikitech
  # Hourly recovery for pending notes. The job's enqueue guard excludes owned retries and
  # rejected credentials; deferred outages are resumed from their durable payload. CYRA-1281
  class ProcessPendingNotesJob < ApplicationJob
    queue_as :batch

    def perform
      return if Ai::Feature.disabled?(:wikitech)

      Wikitech::Note.status_pending.where(created_at: ...1.hour.ago).in_batches do |batch|
        batch.pluck(:id).each do |note_id|
          next unless Ai::WorkItem.enqueue_allowed?(Wikitech::ProcessNoteJob.new(note_id: note_id))

          Wikitech::ProcessNoteJob.perform_later(note_id: note_id)
        end
      end
    end
  end
end
