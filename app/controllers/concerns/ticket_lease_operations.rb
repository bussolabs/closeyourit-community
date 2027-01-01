# frozen_string_literal: true

# Taking charge of a ticket from the page and from the CLI. The two share the identity of the work, so a ticket
# taken in one is released in the other and no client has to remember its run.
module TicketLeaseOperations
  extend ActiveSupport::Concern

  # A working day. A script passes a short time and renews it, so a dead process frees the ticket soon.
  DEFAULT_LEASE_SECONDS = 8.hours.to_i

  private

  # The run that holds the ticket for this account now; otherwise a new one, because each taking is a work of
  # its own and an old script must not touch it.
  def lease_run_id(ticket, account, prefix:)
    lease = ticket.active_lease
    lease&.account_id == account.id ? lease.run_id : "#{prefix}:#{SecureRandom.uuid}"
  end
end
