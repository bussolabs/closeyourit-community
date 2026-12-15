# frozen_string_literal: true

class CreateAgentsPullRequestOperations < ActiveRecord::Migration[8.1]
  def change
    add_column :github_pull_requests, :human_created, :boolean, null: false, default: false
    create_table :agents_pull_request_operations, id: :uuid do |t|
      t.references :ticket, type: :uuid, null: false, foreign_key: { to_table: :ticketing_tickets, on_delete: :cascade }
      t.references :repository, type: :uuid, null: false, foreign_key: { to_table: :github_repositories, on_delete: :cascade }
      t.integer :number, null: false
      t.uuid :origin_workflow_id, null: false
      t.uuid :origin_attempt_id, null: false
      t.datetime :origin_started_at, null: false
      t.datetime :recorded_at, null: false
      t.string :desired_state, null: false, default: "open"
      t.uuid :operation_key, null: false
      t.uuid :workflow_id, null: false
      t.boolean :pending, null: false, default: false
      t.string :closed_at_remote
      t.bigint :closed_event_id
      t.string :last_error
      t.timestamps
    end
    add_index :agents_pull_request_operations, %i[repository_id number], unique: true
    add_index :agents_pull_request_operations, :pending, where: "pending = true"
  end
end
