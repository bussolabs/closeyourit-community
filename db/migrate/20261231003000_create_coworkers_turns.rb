# frozen_string_literal: true

class CreateCoworkersTurns < ActiveRecord::Migration[8.1]
  def change
    create_table :coworkers_turns, id: :uuid do |t|
      t.uuid :organization_id, :account_id, :message_id, :device_id, null: false
      # Empty for the director, who belongs to no team.
      t.uuid :puck_id
      t.string :status, null: false, default: "waiting"
      t.integer :attempts, null: false, default: 0
      t.uuid :attempt_id
      t.datetime :offered_until, :answered_at
      t.text :reply
      t.timestamps
      t.index :message_id, unique: true
      t.index %i[device_id created_at], where: "status = 'waiting'", name: "pending_coworkers_turns"
      t.check_constraint "status IN ('waiting', 'answered', 'failed')", name: "turn_status"
      t.check_constraint "(status = 'answered') = (reply IS NOT NULL AND answered_at IS NOT NULL)", name: "turn_answer"
      t.check_constraint "(attempts = 0) = (attempt_id IS NULL)", name: "turn_attempt"
    end
    add_foreign_key :coworkers_turns, :organizations, on_delete: :cascade
    add_foreign_key :coworkers_turns, :accounts
    add_foreign_key :coworkers_turns, :chat_messages, column: :message_id, on_delete: :cascade
    add_foreign_key :coworkers_turns, :coworkers_devices, column: :device_id
  end
end
