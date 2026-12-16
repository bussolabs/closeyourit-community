# frozen_string_literal: true

module Alerting
  # Scheduled at expiry; the same job recovers missed preparation/enqueue.
  class ErrorEmailSummaryJob < ApplicationJob
    queue_as :notifications
    limits_concurrency to: 1, key: ->(window_id = nil) { window_id || "periodic" }, duration: 5.minutes, on_conflict: :discard

    def perform(window_id = nil)
      retries = Alerting::Notification.where(subject_type: ErrorEmailWindow.name, via: :email, status: %i[failed pending])
      windows = ErrorEmailWindow.where(closed_at: nil).or(ErrorEmailWindow.where(id: retries.select(:subject_id)))
                                .where(expires_at: ..Time.current)
      windows = windows.where(id: window_id) if window_id
      windows.find_each { |window| close(window) }
    end

    private

    def close(window)
      window.with_lock do
        notification = window.summary_notification
        if notification
          recover(notification)
        elsif window.closed_at.nil?
          ErrorEmailSummary.new(window).prepare
        end
        window.update!(closed_at: Time.current) if window.closed_at.nil?
      end
    end

    # A failed delivery or an enqueue never recorded can be retried. The delivery job locks the
    # notification and checks :sent, so repeated recovery jobs cannot send it twice. CYRA-1250
    def recover(notification)
      lost_enqueue = notification.status_pending? && notification.delivery_job_id.nil? &&
        notification.delivery_started_at && notification.delivery_started_at < 15.minutes.ago
      return unless notification.status_failed? || lost_enqueue
      return unless ErrorEmailSummary.refresh(notification)

      ::Notifications::EmailInFlight.start([ notification.id ])
      job = AlertsMailer.error_summary(notification).deliver_later
      ::Notifications::EmailInFlight.track([ notification.id ], job)
    end
  end
end
