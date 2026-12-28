# frozen_string_literal: true

# CYRA-1460 — nightly security updates: the switch of each server (off) and one row per server per night.
# The partial unique index is what keeps a single server at work in an organization.
class CreateServersNightlyRuns < ActiveRecord::Migration[8.1]
  def change
    add_column :servers_hosts, :nightly_updates, :boolean, default: false, null: false

    create_table :servers_nightly_runs, id: :uuid do |t|
      t.references :organization, type: :uuid, null: false, index: false, foreign_key: true
      t.references :host, type: :uuid, null: false, index: false,
                          foreign_key: { to_table: :servers_hosts, on_delete: :cascade }
      t.references :action, type: :uuid, foreign_key: { to_table: :servers_actions, on_delete: :nullify }
      t.date :night, null: false
      t.integer :status, default: 0, null: false
      t.string :reason
      t.integer :reason_count, default: 0, null: false
      t.datetime :finished_at
      t.timestamps

      t.index %i[host_id night], unique: true
      t.index %i[organization_id night]
      t.index :organization_id, unique: true, where: "status = 0", name: "index_servers_nightly_runs_one_running"
    end
  end
end
