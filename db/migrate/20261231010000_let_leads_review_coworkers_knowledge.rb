# frozen_string_literal: true

class LetLeadsReviewCoworkersKnowledge < ActiveRecord::Migration[8.1]
  def change
    change_table :coworkers_knowledge_entries, bulk: true do |t|
      # Learned while reading other people's text: only a person can approve it.
      t.boolean :external, null: false, default: false
      # Empty when a person decided.
      t.uuid :reviewer_puck_id
      t.text :review_note
      t.check_constraint "reviewer_puck_id IS NULL OR (reviewed_at IS NOT NULL AND NOT external)", name: "knowledge_lead_review"
    end
    change_table :coworkers_turns, bulk: true do |t|
      t.change_null :message_id, true
      t.uuid :knowledge_entry_id
      t.index :knowledge_entry_id, unique: true
      t.check_constraint "(message_id IS NULL) <> (knowledge_entry_id IS NULL)", name: "turn_subject"
    end
    add_foreign_key :coworkers_turns, :coworkers_knowledge_entries, column: :knowledge_entry_id, on_delete: :cascade
  end
end
