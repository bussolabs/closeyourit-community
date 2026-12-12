# frozen_string_literal: true

module Agents
  module Leases
    # The machine reads `command: stop` at its next renewal, which frees the ticket. The lease keeps a few
    # minutes, not the hours of its phase, so a machine that no longer answers frees it on its own.
    class RequestStop < Steering
      private

      def steer(lease, now)
        lease.update!(stop_requested_at: now, stop_requested_by: @actor,
                      expires_at: [ lease.expires_at, now + Agents::Constants::LEASE_STOP_GRACE ].min)
        Agents::Leases::StopWork.call(lease:, actor: @actor)
      end
    end
  end
end
