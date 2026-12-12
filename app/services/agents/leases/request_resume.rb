# frozen_string_literal: true

module Agents
  module Leases
    # The machine reads `command: continue` again and keeps the ticket and the work it has done.
    class RequestResume < Steering
      private

      def steer(lease, _now)
        return unless lease.paused?

        lease.update!(pause_requested_at: nil, pause_requested_by: nil)
        record(lease, "agent_work_resumed")
      end
    end
  end
end
