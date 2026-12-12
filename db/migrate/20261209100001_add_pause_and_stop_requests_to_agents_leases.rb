# frozen_string_literal: true

# CYRA-1134 — who asked a machine to pause or stop its work on a ticket, and when. The machine reads the
# request in the answer to its next renewal; the row goes away with the lease.
class AddPauseAndStopRequestsToAgentsLeases < ActiveRecord::Migration[8.1]
  def change
    change_table :agents_leases, bulk: true do |t|
      t.datetime :pause_requested_at
      t.references :pause_requested_by, type: :uuid, null: true,
                                        foreign_key: { to_table: :accounts, on_delete: :nullify }
      t.datetime :stop_requested_at
      t.references :stop_requested_by, type: :uuid, null: true,
                                       foreign_key: { to_table: :accounts, on_delete: :nullify }
    end
  end
end
