# frozen_string_literal: true

# CYAU-286 — a proposal written from an approved attempt points back to it. Unique: at most one per attempt.
class AddSourceAttemptToKnowledgePages < ActiveRecord::Migration[8.1]
  def change
    add_reference :knowledge_pages, :source_attempt, type: :uuid, index: { unique: true },
                  foreign_key: { to_table: :agents_attempts, on_delete: :nullify }
  end
end
