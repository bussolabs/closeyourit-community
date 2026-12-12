# frozen_string_literal: true

module Agents
  module Leases
    # A person pauses, resumes or stops the work a machine holds on one ticket (CYRA-1134). The request
    # is written on the lease and reaches the machine in the answer to its next renewal. The permission
    # (agents.manage) is checked by the controller. A pressed-twice request changes nothing.
    class Steering < ApplicationService
      def initialize(ticket:, actor:)
        @ticket = ticket
        @actor = actor
      end

      def call
        ApplicationRecord.transaction do
          @ticket.lock!
          lease = Agents::Lease.lock.find_by(ticket: @ticket)
          now = Agents::Leases::Clock.current
          next not_steerable unless lease&.steerable_at?(now)
          next Result.ok(lease) if lease.stop_requested?

          steer(lease, now)
          Result.ok(lease)
        end
      end

      private

      def record(lease, action)
        Ticketing::RecordActivity.call(ticket: @ticket, action:, actor: @actor,
                                       data: { host: lease.host&.hostname, phase: lease.execution_phase,
                                               run_id: lease.run_id })
      end

      def not_steerable
        Result.err(AppError.new("Nessuna macchina sta lavorando questo ticket",
                                code: "R409-LEASE-007", status: :conflict))
      end
    end
  end
end
