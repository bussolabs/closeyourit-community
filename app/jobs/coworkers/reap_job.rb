module Coworkers
  class ReapJob < ApplicationJob
    queue_as :maintenance
    limits_concurrency to: 1, key: "periodic", duration: 5.minutes, on_conflict: :discard

    def perform
      return unless Coworkers.enabled? && Coworkers.remote?
      # Revoked owners still need their abandoned executions finalized.
      Limits.reap(Run.all, leases: true)
    end
  end
end
