# frozen_string_literal: true

module Agents
  # CYAU-283 — the conversations of past attempts go after their retention.
  class PruneConversationsJob < ApplicationJob
    queue_as :batch

    def perform
      AttemptConversation.where(created_at: ...AttemptConversation::RETENTION.ago).in_batches(&:delete_all)
    end
  end
end
