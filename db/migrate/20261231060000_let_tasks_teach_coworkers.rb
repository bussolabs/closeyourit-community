# frozen_string_literal: true

class LetTasksTeachCoworkers < ActiveRecord::Migration[8.1]
  def change
    # A Puck learns from a chat run or from a task it delivered. Never from both.
    add_column :coworkers_knowledge_entries, :source_attempt_id, :uuid
    remove_check_constraint :coworkers_knowledge_entries, "(author_puck_id IS NULL) = (source_run_id IS NULL)", name: "knowledge_origin"
    add_check_constraint :coworkers_knowledge_entries,
                         "num_nonnulls(source_run_id, source_attempt_id) = CASE WHEN author_puck_id IS NULL THEN 0 ELSE 1 END", name: "knowledge_origin"
    add_column :coworkers_memory_notes, :task_attempt_id, :uuid
    add_index :coworkers_memory_notes, :task_attempt_id, unique: true, where: "task_attempt_id IS NOT NULL"
    add_foreign_key :coworkers_memory_notes, :coworkers_task_attempts, column: :task_attempt_id, on_delete: :nullify
  end
end
