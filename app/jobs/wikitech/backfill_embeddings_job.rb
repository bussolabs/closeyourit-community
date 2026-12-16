# frozen_string_literal: true

module Wikitech
  # Re-embeds the cards whose checksum is stale (never embedded, text changed, new model). Nightly in
  # recurring.yml like the other domains, and started at once after an embedding model change.
  class BackfillEmbeddingsJob < ApplicationJob
    queue_as :batch

    def perform
      rows = Wikitech::Entry.select(
        :id, :embedding_checksum, :organization_id, :name, :summary, :facts, :categories, :repo_meta,
        "embedding IS NOT NULL AS has_embedding"
      )
      rows.find_each do |entry|
        next if entry[:has_embedding] && entry.embedding_checksum == Wikitech::EmbeddingText.checksum(entry: entry)

        Wikitech::EmbedEntryJob.perform_later(entry_id: entry.id)
      end
    end
  end
end
