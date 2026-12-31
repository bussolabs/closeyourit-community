# frozen_string_literal: true

module Coworkers
  module Assignments
    # A heartbeat describes connectivity only. Admission always runs separately.
    module Availability
      def self.reason(organization, account_id)
        return "task_capacity" unless Limits.available?(organization, "task")
        return "budget_exhausted" unless Budget.allows?(organization, Limits.tokens("task"))

        mac = Device.macs.live.where(organization:, account_id:).select(:last_seen_at, :revoked_at).take
        mac&.online? ? "waiting_for_dispatch" : "mac_unavailable"
      end
    end
  end
end
