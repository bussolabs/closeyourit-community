# frozen_string_literal: true

class CreateAiOutagesAndWorkItems < ActiveRecord::Migration[8.1]
  def change
    create_table :ai_outage_reports do |t|
      t.string :event_id, null: false
      t.string :organization_key, null: false
      t.string :service, null: false
      t.datetime :started_at, null: false
      t.datetime :delivered_at
      t.timestamps
      t.index :event_id, unique: true
      t.index :delivered_at
    end

    create_table :ai_outages do |t|
      t.string :organization_key, null: false
      t.string :service, null: false
      t.datetime :started_at
      t.datetime :reported_at
      t.timestamps
      t.index [ :organization_key, :service ], unique: true
    end

    create_table :ai_work_items do |t|
      t.string :identity, null: false
      t.string :job_id, null: false
      t.string :state, null: false, default: "running"
      t.jsonb :payload, null: false, default: {}
      t.datetime :next_attempt_at
      t.datetime :dispatched_at
      t.timestamps
      t.index :identity, unique: true
      t.index :next_attempt_at
    end
  end
end
