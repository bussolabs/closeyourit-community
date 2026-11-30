# frozen_string_literal: true

# CYRA-1223 — the morning summary of the day before: one per organization and day, written once and read as it
# was. Each line remembers its ticket and the project the ticket was in that day. The unique index is what keeps a
# second run on the same day, or two runs at once, from writing a second summary.
class CreateAgentsDailySummaries < ActiveRecord::Migration[8.1]
  def change
    create_table :agents_daily_summaries, id: :uuid do |t|
      t.uuid :organization_id, null: false
      t.date :day, null: false
      t.timestamps
    end

    add_index :agents_daily_summaries, %i[organization_id day], unique: true,
              name: "index_agents_daily_summaries_identity"
    add_index :agents_daily_summaries, :day
    add_foreign_key :agents_daily_summaries, :organizations, on_delete: :cascade

    create_table :agents_daily_summary_lines, id: :uuid do |t|
      t.uuid :summary_id, null: false
      t.uuid :ticket_id, null: false
      t.uuid :project_id, null: false
      t.string :kind, null: false
      t.string :phase
      t.text :reason
      t.boolean :hands_off, null: false, default: false
      t.boolean :marked_by_person, null: false, default: false
      t.datetime :occurred_at
      t.timestamps
    end

    add_index :agents_daily_summary_lines, :summary_id
    add_index :agents_daily_summary_lines, :ticket_id
    add_index :agents_daily_summary_lines, :project_id
    add_foreign_key :agents_daily_summary_lines, :agents_daily_summaries, column: :summary_id, on_delete: :cascade
    add_foreign_key :agents_daily_summary_lines, :ticketing_tickets, column: :ticket_id, on_delete: :cascade
    add_foreign_key :agents_daily_summary_lines, :projects, on_delete: :cascade
  end
end
