# frozen_string_literal: true

class CreateCommunityCounts < ActiveRecord::Migration[8.1]
  def change
    add_column :settings_global, :community_count_id, :uuid
    add_column :settings_global, :community_count_day, :date

    create_table :community_counts, id: :uuid do |t|
      t.string :fingerprint, limit: 64, null: false, index: { unique: true }
      t.string :version, limit: 48, null: false
      t.datetime :last_seen_at, null: false, index: true
    end
  end
end
