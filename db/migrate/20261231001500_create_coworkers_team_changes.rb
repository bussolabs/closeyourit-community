# frozen_string_literal: true

class CreateCoworkersTeamChanges < ActiveRecord::Migration[8.1]
  def change
    create_table :coworkers_team_changes, id: :uuid do |t|
      t.uuid :organization_id, :account_id, :message_id, null: false
      t.integer :position, null: false
      t.string :action, :status, null: false
      t.string :refusal
      t.text :reason
      # Kept after an undo removes the team, so they are not foreign keys.
      t.uuid :team_id, :puck_id
      # Empty when the director decided.
      t.uuid :actor_puck_id
      t.uuid :undone_by_id
      t.datetime :undone_at
      t.timestamps
      t.index %i[message_id position], unique: true
      t.index %i[organization_id team_id]
      t.check_constraint "status IN ('applied', 'refused', 'undone')", name: "team_change_status"
      t.check_constraint "(status = 'refused') = (refusal IS NOT NULL)", name: "team_change_refusal"
      t.check_constraint "(status = 'undone') = (undone_at IS NOT NULL AND undone_by_id IS NOT NULL)", name: "team_change_undo"
    end
    add_foreign_key :coworkers_team_changes, :organizations, on_delete: :cascade
    add_foreign_key :coworkers_team_changes, :accounts
    add_foreign_key :coworkers_team_changes, :chat_messages, column: :message_id, on_delete: :cascade
  end
end
