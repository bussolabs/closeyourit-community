# frozen_string_literal: true

# Sends every email of the product (ApplicationMailer.delivery_job), in place of Rails' own job, which
# never retries: one network blip and the email was lost (CYRA-1225). Same rule as ApplicationJob —
# only a TransientFailure is retried, at most MAX_ATTEMPTS times — whether the post is SES or SMTP.
#
# When the email is given up, its notifications are closed at once (Notifications::EmailInFlight):
# the error still raises, so the job lands among the failed ones and somebody sees it.
class MailDeliveryJob < ActionMailer::MailDeliveryJob
  # Serialize summary retries around delivery; ordinary emails keep the common path. CYRA-1250
  def perform(mailer, mail_method, delivery_method, args:, **options)
    summaries = args.flatten.grep(Alerting::Notification).select { |notification| Alerting::ErrorEmailSummary.summary?(notification) }
    return super if summaries.empty?

    Alerting::Notification.transaction do
      Alerting::Notification.where(id: summaries.map(&:id)).order(:id).lock.load
      super
    end
  end

  rescue_from StandardError do |error|
    settle_notifications
    handle_exception_with_mailer_class(error)
  end

  # Declared after the handler above, so it wins for the errors it matches.
  retry_on TransientFailure, wait: :polynomially_longer, attempts: ApplicationJob::MAX_ATTEMPTS do |job, error|
    job.settle_notifications
    raise error
  end

  def settle_notifications
    ids = notification_ids
    Notifications::EmailInFlight.settle(ids, job_id: job_id) if ids.any?
  end

  private

  # The mailers that track a delivery take their notifications as arguments: one, or a list for a digest.
  def notification_ids
    options = arguments.last
    return [] unless options.is_a?(Hash)

    Array(options[:args]).flatten.grep(Alerting::Notification).map(&:id)
  end
end
