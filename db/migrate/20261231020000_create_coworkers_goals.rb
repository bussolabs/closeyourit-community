# frozen_string_literal: true

class CreateCoworkersGoals < ActiveRecord::Migration[8.1]
  def change
    create_table :coworkers_goals, id: :uuid do |t|
      t.uuid :organization_id, :account_id, null: false
      # The request it came from. Empty once that message is removed.
      t.uuid :message_id
      t.string :title, null: false
      t.text :outcome, null: false
      t.string :status, null: false, default: "proposed"
      t.datetime :decided_at
      t.timestamps
      t.index %i[organization_id account_id status]
      t.index :message_id
      t.check_constraint "status IN ('proposed', 'approved', 'declined', 'stopped', 'completed')", name: "goal_status"
      t.check_constraint "(status = 'proposed') = (decided_at IS NULL)", name: "goal_decision"
    end
    add_foreign_key :coworkers_goals, :organizations, on_delete: :cascade
    add_foreign_key :coworkers_goals, :accounts
    add_foreign_key :coworkers_goals, :chat_messages, column: :message_id, on_delete: :nullify

    create_table :coworkers_tasks, id: :uuid do |t|
      t.uuid :organization_id, :account_id, :goal_id, :project_id, :team_id, null: false
      t.uuid :parent_id, :ticket_id
      # Who does it. Empty while the team lead has not decided.
      t.uuid :puck_id
      # Empty when the director wrote it.
      t.uuid :author_puck_id
      t.integer :position, null: false
      t.string :title, :folder, null: false
      t.text :outcome, null: false
      t.string :status, null: false, default: "proposed"
      t.timestamps
      t.index %i[goal_id position], unique: true
      t.index :ticket_id, unique: true
      t.index %i[team_id status]
      t.index %i[puck_id status]
      t.check_constraint "status IN ('proposed', 'open', 'working', 'delivered', 'blocked', 'done', 'failed', 'cancelled')", name: "task_status"
      t.check_constraint "status IN ('proposed', 'cancelled') OR ticket_id IS NOT NULL", name: "task_ticket"
    end
    add_foreign_key :coworkers_tasks, :coworkers_goals, column: :goal_id, on_delete: :cascade
    add_foreign_key :coworkers_tasks, :coworkers_tasks, column: :parent_id, on_delete: :cascade

    create_table :coworkers_task_links, id: :uuid do |t|
      t.uuid :task_id, :blocker_id, null: false
      t.index %i[task_id blocker_id], unique: true
      t.index :blocker_id
      t.check_constraint "task_id <> blocker_id", name: "task_link_self"
    end
    add_foreign_key :coworkers_task_links, :coworkers_tasks, column: :task_id, on_delete: :cascade
    add_foreign_key :coworkers_task_links, :coworkers_tasks, column: :blocker_id, on_delete: :cascade

    add_column :coworkers_team_changes, :goal_id, :uuid
  end
end
