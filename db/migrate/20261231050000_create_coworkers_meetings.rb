# frozen_string_literal: true

class CreateCoworkersMeetings < ActiveRecord::Migration[8.1]
  def change
    # When a person wants the daily summary. No row means the meeting is off.
    create_table :coworkers_meeting_plans, id: :uuid do |t|
      t.uuid :organization_id, :account_id, null: false
      t.integer :hour, null: false, default: 9
      t.integer :minute, null: false, default: 0
      t.string :time_zone, null: false
      t.boolean :paused, null: false, default: false
      t.datetime :next_run_at, null: false
      t.timestamps
      t.index %i[organization_id account_id], unique: true
      t.index :next_run_at, where: "NOT paused"
      t.check_constraint "hour BETWEEN 0 AND 23 AND minute BETWEEN 0 AND 59", name: "meeting_time"
    end
    add_foreign_key :coworkers_meeting_plans, :organizations, on_delete: :cascade
    add_foreign_key :coworkers_meeting_plans, :accounts, on_delete: :cascade

    # One summary for each slot. Lines point to tasks: titles are read again with the reader's permissions.
    create_table :coworkers_meetings, id: :uuid do |t|
      t.uuid :plan_id, null: false
      t.datetime :scheduled_at, :covers_from, :covers_to, :synced_at, null: false
      t.jsonb :lines, null: false, default: []
      t.datetime :created_at, null: false
      t.index %i[plan_id scheduled_at], unique: true
    end
    add_foreign_key :coworkers_meetings, :coworkers_meeting_plans, column: :plan_id, on_delete: :cascade
  end
end
