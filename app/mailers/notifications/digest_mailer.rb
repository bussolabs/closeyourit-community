# frozen_string_literal: true

module Notifications
  # Email di riepilogo (digest) delle notifiche trattenute per la cadenza daily/weekly. La view vive
  # sotto app/views/mails/notifications/digest_mailer/ (template_path proc in ApplicationMailer).
  class DigestMailer < ApplicationMailer
    before_deliver { throw :abort if @notifications.empty? }

    def summary(account, organization, notifications)
      @account = account
      @organization = organization
      @notifications = notifications.select { |notification| Alerting::ErrorEmailSummary.refresh(notification, digest: true) }
      track_delivery(@notifications)

      mail to: account.email,
           subject: t("notifications.digest.mailer.summary", count: @notifications.size)
    end
  end
end
