# frozen_string_literal: true

# CYAG-25 — the TCP ports the agent sees listening, and the ones that stopped listening. NULL
# listening_ports = never collected (old agent, collection off), [] = collected, nothing listening.
class AddListeningPortsToServersHosts < ActiveRecord::Migration[8.1]
  def change
    add_column :servers_hosts, :listening_ports, :jsonb
    add_column :servers_hosts, :gone_ports, :jsonb, default: [], null: false
  end
end
