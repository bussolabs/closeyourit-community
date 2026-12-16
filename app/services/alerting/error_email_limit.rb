# frozen_string_literal: true

module Alerting
  # Called inside the rule lock, after notification dedup and only for immediate email. CYRA-1250
  module ErrorEmailLimit
    def self.admit?(notification)
      now = Time.current
      window = ErrorEmailWindow.where(rule_id: notification.rule_id, account_id: notification.account_id)
                               .where("expires_at > ?", now).first
      window ||= ErrorEmailWindow.create!(rule: notification.rule, account: notification.account,
                                         expires_at: now + ErrorEmailWindow::DURATION)
      return false if window.entries.exists?(group_id: notification.subject_id)

      immediate = window.immediate_count < ErrorEmailWindow::LIMIT
      window.entries.create!(group_id: notification.subject_id, immediate: immediate)
      window.update!(immediate_count: window.immediate_count + 1) if immediate
      immediate
    end
  end
end
