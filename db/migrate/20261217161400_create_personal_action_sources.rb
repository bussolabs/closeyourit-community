# frozen_string_literal: true

class CreatePersonalActionSources < ActiveRecord::Migration[8.1]
  def change
    add_column :settings_global, :google_intake_client_id, :string
    add_column :settings_global, :google_intake_client_secret, :text
    create_table :personal_action_sources, id: :uuid do |t|
      t.references :membership, type: :uuid, null: false, foreign_key: { to_table: :connections_memberships, on_delete: :cascade }
      t.string :provider, null: false
      t.text :authorization
      t.text :previews
      t.datetime :synced_at
      t.boolean :failed, null: false, default: false
      t.timestamps
      t.index %i[membership_id provider], unique: true
    end
  end
end
