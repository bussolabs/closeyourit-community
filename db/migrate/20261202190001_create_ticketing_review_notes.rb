# frozen_string_literal: true

# A reviewer's note on one line or a group of lines of the delivered code, sent to the machine on the next round (CYRA-1135).
class CreateTicketingReviewNotes < ActiveRecord::Migration[8.1]
  def change
    create_table :ticketing_review_notes, id: :uuid do |t|
      t.references :ticket, type: :uuid, null: false, foreign_key: { to_table: :ticketing_tickets, on_delete: :cascade }
      t.references :author, type: :uuid, null: false, foreign_key: { to_table: :accounts, on_delete: :cascade }
      t.string :path, null: false
      t.integer :start_line, null: false
      t.integer :end_line, null: false
      t.text :body, null: false
      t.string :head_sha
      t.datetime :sent_at
      t.references :sent_attempt, type: :uuid, foreign_key: { to_table: :agents_attempts, on_delete: :nullify }
      t.timestamps
      t.check_constraint "start_line > 0", name: "ticketing_review_notes_start_line_positive"
      t.check_constraint "end_line >= start_line", name: "ticketing_review_notes_range_ordered"
    end
  end
end
