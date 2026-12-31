# frozen_string_literal: true

class AddExecutionRouteToTicketingTickets < ActiveRecord::Migration[8.1]
  def change
    add_column :ticketing_tickets, :execution_destination, :string, null: false, default: "legacy"
    add_column :ticketing_tickets, :execution_version, :integer, null: false, default: 0
    # Keep the reference even if the source conversation is later removed. Missing grants fail closed.
    add_column :ticketing_tickets, :execution_proposal_id, :uuid
    add_column :ticketing_tickets, :execution_claim_id, :uuid
    add_column :ticketing_tickets, :execution_claim_until, :datetime
    add_index :ticketing_tickets, :execution_claim_id, unique: true, where: "execution_claim_id IS NOT NULL"
    add_check_constraint :ticketing_tickets, <<~SQL.squish, name: "ticket_execution_route"
      ((execution_destination = 'legacy' AND execution_version = 0 AND execution_proposal_id IS NULL)
        OR (execution_destination IN ('automator', 'manual', 'puckies')
            AND execution_version > 0 AND execution_proposal_id IS NOT NULL))
      AND ((execution_claim_id IS NULL AND execution_claim_until IS NULL)
        OR (execution_destination = 'puckies' AND execution_claim_id IS NOT NULL AND execution_claim_until IS NOT NULL))
    SQL
  end
end
