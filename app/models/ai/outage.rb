# frozen_string_literal: true

module Ai
  # Unique scope and row locks serialize incident opening, reporting and recovery across workers.
  # No expiry: only a successful response closes an incident. CYRA-1281
  class Outage < ApplicationRecord
    def self.failed(error, report: false)
      incident = create_or_find_by!(organization_key: error.organization_key, service: error.service)
      incident.with_lock do
        incident.started_at ||= Time.current
        if report && incident.reported_at.nil?
          incident.reported_at = Time.current
          OutageReport.create!(event_id: SecureRandom.hex(16), organization_key: incident.organization_key,
                               service: incident.service, started_at: incident.started_at)
        end
        incident.save!
      end
    end

    def self.recovered(service:, organization_key: Current.organization&.id.to_s.presence || "platform")
      incident = where.not(started_at: nil).find_by(organization_key:, service:)
      incident&.with_lock { incident.update!(started_at: nil, reported_at: nil) }
    end
  end
end
