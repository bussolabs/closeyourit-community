# frozen_string_literal: true

class CreateCoworkersTaskAttempts < ActiveRecord::Migration[8.1]
  def change
    # One try of one Puck at one task. The Mac chooses the identifier, so a lost reply can be repeated.
    create_table :coworkers_task_attempts, id: :uuid, default: nil do |t|
      t.uuid :task_id, :puck_id, :device_id, null: false
      t.string :status, null: false, default: "working"
      t.text :note
      t.jsonb :evidence
      t.datetime :expires_at, null: false
      t.datetime :finished_at
      t.timestamps
      t.index %i[task_id created_at]
      t.index :task_id, unique: true, where: "status = 'working'", name: "working_task_attempt"
      t.index :device_id, unique: true, where: "status = 'working'", name: "working_device_attempt"
      t.check_constraint "status IN ('working', 'delivered', 'blocked', 'failed', 'lost')", name: "task_attempt_status"
      t.check_constraint "(status = 'working') = (finished_at IS NULL)", name: "task_attempt_end"
    end
    add_foreign_key :coworkers_task_attempts, :coworkers_tasks, column: :task_id, on_delete: :cascade
    add_foreign_key :coworkers_task_attempts, :coworkers_devices, column: :device_id

    # Who has to answer for a task that cannot go on by itself.
    add_column :coworkers_tasks, :waits_for, :string
    add_check_constraint :coworkers_tasks, "waits_for IN ('lead', 'director', 'owner')", name: "task_waits_for"
  end
end
