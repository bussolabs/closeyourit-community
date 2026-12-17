# frozen_string_literal: true

class CreateAgentsAttemptConversations < ActiveRecord::Migration[8.1]
  def change
    create_table :agents_attempt_conversations, id: :uuid do |t|
      t.references :attempt, type: :uuid, null: false, index: { unique: true },
                             foreign_key: { to_table: :agents_attempts, on_delete: :cascade }
      t.jsonb :messages, null: false
      t.boolean :truncated, null: false, default: false
      t.timestamps
      t.index :created_at
    end
  end
end
