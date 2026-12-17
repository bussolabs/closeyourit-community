# frozen_string_literal: true

# CYRA-1137 — the phones of each person, where push notifications go. The delivery token is stored
# encrypted; its digest is what finds the same phone again when the app registers it twice.
class CreatePushDevices < ActiveRecord::Migration[8.1]
  def change
    create_table :push_devices, id: :uuid do |t|
      t.references :account, type: :uuid, null: false, foreign_key: { on_delete: :cascade }
      t.integer :platform, null: false
      t.text :token, null: false
      t.string :token_digest, null: false
      t.string :name
      t.boolean :sandbox, default: false, null: false
      t.datetime :last_registered_at
      t.timestamps
    end
    add_index :push_devices, :token_digest, unique: true
  end
end
