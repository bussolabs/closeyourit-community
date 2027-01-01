# frozen_string_literal: true

module Ticketing
  module Leases
    class Renew < Operation
      def call
        with_ticket_lease(timed: true) do |lease, now|
          next missing unless lease&.active_at?(now)
          next held(lease) unless mine?(lease)
          next Coworkers::Assignments::Route.conflict unless open_to_account?

          lease.update!(expires_at: now + @ttl_seconds)
          Result.ok(lease)
        end
      end
    end
  end
end
