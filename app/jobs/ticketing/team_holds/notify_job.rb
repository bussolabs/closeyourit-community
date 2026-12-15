# frozen_string_literal: true

module Ticketing
  module TeamHolds
    # The queue has its own database: enqueue even when an enclosing ticket transaction rolls back.
    # Only persisted identities cross that boundary; recipients are checked at delivery. CYRA-1310
    class NotifyJob < ApplicationJob
      self.enqueue_after_transaction_commit = false
      queue_as :notifications

      def perform(ticket_id:, workflow_id:, customer_id:, fingerprint:)
        ticket = Ticketing::Ticket.find_by(id: ticket_id)
        workflow = Agents::Workflow.find_by(id: workflow_id, ticket_id:)
        customer = Accounts::Account.find_by(id: customer_id)
        return unless ticket && workflow && customer

        Notify.call(ticket:, workflow:, customer:, fingerprint:)
      end
    end
  end
end
