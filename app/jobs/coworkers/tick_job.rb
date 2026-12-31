module Coworkers
  # Every minute: start the watch checks that are due (CYRA-1011) and write the daily summaries of the
  # local teams (CYRA-1493). Saved schedules no longer start here: work happens in the Mac app (CYRA-1510).
  # A team Puck's checks run as its creator, while they may still act (CYRA-1023).
  class TickJob < ApplicationJob
    queue_as :maintenance
    limits_concurrency to: 1, key: "periodic", duration: 5.minutes, on_conflict: :discard
    BATCH = 50

    def perform(at = Time.current)
      return unless Coworkers.enabled?

      due_watches(at).each { |puck| Coworkers.can_act?(puck.account, puck) ? Watch.check(puck, at: at) : puck.update_columns(watch_next_at: at + puck.watch_every_minutes.minutes) }
      MeetingPlan.due(at).order(:next_run_at).limit(BATCH).each { |plan| Meetings::Write.call(plan:, at:) } if Coworkers.macs?
    end

    private

    def due_watches(at)
      Puck.where.not(watch_every_minutes: nil).where("watch_next_at IS NULL OR watch_next_at <= ?", at)
          .includes(:account, :organization).order(Arel.sql("watch_next_at NULLS FIRST"), :id).limit(BATCH)
    end
  end
end
