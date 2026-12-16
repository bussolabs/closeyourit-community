# frozen_string_literal: true

# CYRA-1149 — a bulk change from «Da riordinare», with each ticket as it was before, so it can be undone.
class CreateTicketingBulkActions < ActiveRecord::Migration[8.1]
  def change
    create_table :ticketing_bulk_actions, id: :uuid do |t|
      t.references :organization, type: :uuid, null: false, foreign_key: { on_delete: :cascade }
      t.references :actor, type: :uuid, null: false, foreign_key: { to_table: :accounts, on_delete: :cascade }
      t.integer :kind, null: false
      t.jsonb :entries, null: false, default: []
      t.datetime :undone_at
      t.timestamps
    end
    add_index :ticketing_bulk_actions, %i[actor_id created_at]
  end
end
