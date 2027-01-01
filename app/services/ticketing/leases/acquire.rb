# frozen_string_literal: true

module Ticketing
  module Leases
    # Asking again with the run that holds the ticket is not a conflict with oneself: the same lease comes back
    # with the same end, and `fresh` is false.
    class Acquire < Operation
      Outcome = Data.define(:lease, :fresh)

      def call
        with_ticket_lease(timed: true) do |lease, now|
          next Coworkers::Assignments::Route.conflict unless open_to_account?
          if lease&.active_at?(now)
            next held(lease) unless mine?(lease)
            next Result.ok(Outcome.new(lease:, fresh: false))
          end

          lease ||= Ticketing::Lease.new(ticket: @ticket)
          lease.update!(account: @account, run_id: @run_id, expires_at: now + @ttl_seconds)
          Result.ok(Outcome.new(lease:, fresh: true))
        end
      end
    end
  end
end
