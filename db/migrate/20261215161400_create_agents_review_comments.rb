# frozen_string_literal: true

# CYRA-1136 — the GitHub review threads a person sent to the agent, with the text copied at sending time.
# `attempt_id` is the autopilot attempt whose accepted delivery addressed them; `resolved_at` when the
# server resolved the thread on GitHub.
class CreateAgentsReviewComments < ActiveRecord::Migration[8.1]
  def change
    create_table :agents_review_comments, id: :uuid do |t|
      t.references :workflow, type: :uuid, null: false,
                              foreign_key: { to_table: :agents_workflows, on_delete: :cascade }
      t.references :attempt, type: :uuid, foreign_key: { to_table: :agents_attempts, on_delete: :nullify }
      t.references :sent_by, type: :uuid, foreign_key: { to_table: :accounts, on_delete: :nullify }
      t.string :repository_full_name, null: false
      t.integer :pull_number, null: false
      t.string :thread_id, null: false
      t.string :path
      t.integer :line
      t.string :author_login
      t.text :body, null: false
      t.string :url
      t.boolean :outdated, null: false, default: false
      t.datetime :resolved_at
      t.string :resolve_error_code
      t.timestamps
    end

    # One pending row per thread: sending the same thread twice before a delivery adds nothing.
    add_index :agents_review_comments, %i[workflow_id thread_id], unique: true, where: "attempt_id IS NULL",
                                                                   name: "index_agents_review_comments_pending_thread"
  end
end
