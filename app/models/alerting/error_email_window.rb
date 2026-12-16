# frozen_string_literal: true

module Alerting
  # One rolling email allowance per rule and recipient; rule locks serialize its creation. CYRA-1250
  class ErrorEmailWindow < ApplicationRecord
    self.table_name = "alerting_error_email_windows"

    LIMIT = 10
    DURATION = 10.minutes

    belongs_to :rule, class_name: "Alerting::Rule"
    belongs_to :account, class_name: "Accounts::Account"
    has_many :entries, class_name: "Alerting::ErrorEmailEntry", foreign_key: :window_id,
             inverse_of: :window, dependent: :delete_all

    after_create_commit :schedule_summary

    def organization = rule.organization

    def summary_notification
      Alerting::Notification.find_by(subject: self, via: :email)
    end

    private

    def schedule_summary
      Alerting::ErrorEmailSummaryJob.set(wait_until: expires_at).perform_later(id)
    end
  end
end
