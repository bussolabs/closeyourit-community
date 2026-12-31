# frozen_string_literal: true

class LetLeadsRunCoworkersTasks < ActiveRecord::Migration[8.1]
  def change
    create_table :coworkers_task_events, id: :uuid do |t|
      t.uuid :task_id, null: false
      t.string :kind, null: false
      # Who acted and, for an assignment, who received the task.
      t.uuid :actor_puck_id, :puck_id
      t.text :note
      t.datetime :created_at, null: false
      t.index %i[task_id created_at]
    end
    add_foreign_key :coworkers_task_events, :coworkers_tasks, column: :task_id, on_delete: :cascade

    # A lead also wakes for the work of a goal, without a message.
    add_column :coworkers_turns, :goal_id, :uuid
    add_index :coworkers_turns, %i[goal_id puck_id], unique: true, where: "status = 'waiting'", name: "waiting_goal_turn"
    add_foreign_key :coworkers_turns, :coworkers_goals, column: :goal_id, on_delete: :cascade
    remove_check_constraint :coworkers_turns, "(message_id IS NULL) <> (knowledge_entry_id IS NULL)", name: "turn_subject"
    add_check_constraint :coworkers_turns, "num_nonnulls(message_id, knowledge_entry_id, goal_id) = 1", name: "turn_subject"

    change_column_null :coworkers_team_changes, :message_id, true
    add_column :coworkers_team_changes, :turn_id, :uuid
    add_column :coworkers_team_changes, :task_id, :uuid
    add_index :coworkers_team_changes, %i[turn_id position], unique: true
    add_foreign_key :coworkers_team_changes, :coworkers_turns, column: :turn_id, on_delete: :cascade
    add_check_constraint :coworkers_team_changes, "(message_id IS NULL) <> (turn_id IS NULL)", name: "team_change_source"
  end
end
