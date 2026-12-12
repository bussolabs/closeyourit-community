# frozen_string_literal: true

module Agents
  module Leases
    # The machine reads `command: pause` until someone resumes; past the limit the renewal stops the work.
    class RequestPause < Steering
      private

      def steer(lease, now)
        return if lease.paused?

        lease.update!(pause_requested_at: now, pause_requested_by: @actor)
        record(lease, "agent_work_paused")
      end
    end
  end
end
