# frozen_string_literal: true

module Notifications
  # Closes the email notifications left «being delivered» (CYRA-1225). Time alone proves nothing: a row is
  # closed only after STUCK_AFTER AND when no job can still send it — its job is finished, failed or gone.
  # A job still queued, scheduled for a retry or running keeps its rows :pending. Closing never resends:
  # digest rows wait for the next digest, the others are failed (Notifications::EmailInFlight.settle).
  class SettleStuckDeliveriesJob < ApplicationJob
    queue_as :notifications

    # Well past the three attempts of MailDeliveryJob, whose waits add up to under a minute.
    STUCK_AFTER = 15.minutes

    def perform
      stuck = Alerting::Notification.via_email.status_pending.where(delivery_started_at: ..STUCK_AFTER.ago)
                                    .pluck(:id, :delivery_job_id)
      return if stuck.empty?

      live = live_job_ids(stuck.filter_map(&:last).uniq)
      stuck.reject { |(_, job_id)| live.include?(job_id) }
           .group_by(&:last)
           .each { |job_id, rows| EmailInFlight.settle(rows.map(&:first), job_id: job_id) }
    end

    private

    # A retry is a new Solid Queue row with the same active job id, and the one it replaces is finished.
    def live_job_ids(job_ids)
      return Set.new if job_ids.empty?

      SolidQueue::Job.where(active_job_id: job_ids, finished_at: nil)
                     .where.not(id: SolidQueue::FailedExecution.select(:job_id))
                     .distinct.pluck(:active_job_id).to_set
    end
  end
end
