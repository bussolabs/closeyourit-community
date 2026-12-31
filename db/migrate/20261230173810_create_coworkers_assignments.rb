# frozen_string_literal: true

class CreateCoworkersAssignments < ActiveRecord::Migration[8.1]
  def change
    create_table :coworkers_assignments, id: :uuid do |t|
      t.references :organization, type: :uuid, null: false, foreign_key: { on_delete: :cascade }
      # Historical references survive a removed ticket, conversation or approval.
      t.uuid :project_id, null: false
      t.uuid :ticket_id, null: false
      t.uuid :account_id, null: false
      t.uuid :puck_id, null: false
      t.uuid :run_id, null: false
      t.uuid :proposal_id, null: false
      t.integer :version, null: false
      t.string :status, null: false
      t.text :objective, null: false
      t.integer :token_limit, null: false
      t.integer :runtime_seconds, null: false
      t.datetime :expires_at, null: false
      t.timestamps
      t.index :proposal_id, unique: true
      t.index %i[ticket_id version], unique: true
      t.index :ticket_id, unique: true, where: "status IN ('waiting', 'reserved')", name: "one_open_assignment_per_ticket"
      t.index %i[organization_id account_id puck_id created_at], name: "assignments_by_requester"
      t.check_constraint "status IN ('waiting', 'reserved', 'cancelled', 'superseded')", name: "assignment_status"
      t.check_constraint "version > 0 AND token_limit > 0 AND runtime_seconds > 0", name: "assignment_limits"
    end

    create_table :coworkers_assignment_events, id: :uuid do |t|
      t.references :assignment, type: :uuid, null: false, index: false,
                    foreign_key: { to_table: :coworkers_assignments, on_delete: :cascade }
      t.integer :position, null: false
      t.string :kind, null: false
      t.string :reason
      t.uuid :attempt_id
      t.datetime :expires_at
      t.datetime :created_at, null: false
      t.index %i[assignment_id position], unique: true
      t.index :attempt_id, unique: true, where: "attempt_id IS NOT NULL"
      t.check_constraint "position > 0 AND kind IN ('approved', 'reserved', 'cancelled', 'superseded')", name: "assignment_event"
      t.check_constraint <<~SQL.squish, name: "assignment_attempt_receipt"
        (kind = 'reserved' AND attempt_id IS NOT NULL AND expires_at IS NOT NULL) OR
        (kind <> 'reserved' AND attempt_id IS NULL AND expires_at IS NULL)
      SQL
    end
  end
end
