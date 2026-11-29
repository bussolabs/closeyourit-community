# frozen_string_literal: true

module Notifications
  # The life of an email notification between «handed to the post» and «out» (CYRA-1225). It starts
  # :pending with the time and, once enqueued, the job that carries it; Notifications::DeliveryObserver
  # closes it when the message leaves, and `settle` closes it when its job is gone without sending.
  module EmailInFlight
    module_function

    # Before the enqueue, so a job that runs at once can only find the row already :pending.
    def start(ids)
      Alerting::Notification.where(id: ids).update_all( # rubocop:disable Rails/SkipsModelValidations
        status: Alerting::Notification.statuses[:pending], delivery_started_at: Time.current, delivery_job_id: nil
      )
    end

    # `deliver_later` returns the job, or false when nothing was enqueued: then the id stays empty.
    def track(ids, job)
      return unless job.respond_to?(:job_id)

      in_flight(ids, nil).update_all(delivery_job_id: job.job_id) # rubocop:disable Rails/SkipsModelValidations
    end

    # Only rows still :pending and still carried by this job (or by none): a row the observer marked sent,
    # or one a newer job carries, stays as it is. Digest rows wait for the next digest, the others failed.
    def settle(ids, job_id:)
      rows = in_flight(ids, job_id)
      rows.where.not(digest_bucket: nil).update_all( # rubocop:disable Rails/SkipsModelValidations
        status: Alerting::Notification.statuses[:queued], delivery_started_at: nil, delivery_job_id: nil
      )
      rows.where(digest_bucket: nil).update_all(status: Alerting::Notification.statuses[:failed]) # rubocop:disable Rails/SkipsModelValidations
    end

    def in_flight(ids, job_id)
      Alerting::Notification.via_email.status_pending.where(id: ids, delivery_job_id: [ job_id, nil ].uniq)
    end
  end
end
