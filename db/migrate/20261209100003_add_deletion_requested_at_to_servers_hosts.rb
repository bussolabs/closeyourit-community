# frozen_string_literal: true

# CYRA-1398 — a server is deleted in two steps: the request marks it, a background job prunes its history
# and then the row. Hourly averages were the only history without a cascade and blocked that final delete.
class AddDeletionRequestedAtToServersHosts < ActiveRecord::Migration[8.1]
  def up
    add_column :servers_hosts, :deletion_requested_at, :datetime,
               comment: "Quando è stata chiesta l'eliminazione: il server resta nascosto finché la pulizia non finisce"
    add_index :servers_hosts, :deletion_requested_at, where: "deletion_requested_at IS NOT NULL",
                                                      name: "index_servers_hosts_pending_deletion"

    remove_foreign_key :servers_sample_rollups, :servers_hosts, column: :host_id
    add_foreign_key :servers_sample_rollups, :servers_hosts, column: :host_id, on_delete: :cascade
  end

  def down
    remove_foreign_key :servers_sample_rollups, :servers_hosts, column: :host_id
    add_foreign_key :servers_sample_rollups, :servers_hosts, column: :host_id

    remove_index :servers_hosts, name: "index_servers_hosts_pending_deletion"
    remove_column :servers_hosts, :deletion_requested_at
  end
end
