# frozen_string_literal: true

module Ticketing
  module Leases
    class Release < Operation
      def call
        with_ticket_lease do |lease, now|
          next missing unless lease&.active_at?(now)
          next held(lease) unless mine?(lease)

          lease.destroy!
          Result.ok(true)
        end
      end
    end
  end
end
