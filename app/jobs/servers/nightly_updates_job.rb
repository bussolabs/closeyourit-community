# frozen_string_literal: true

module Servers
  # Moves the nightly security updates one step forward in each organization that uses them. CYRA-1460
  class NightlyUpdatesJob < ApplicationJob
    queue_as :maintenance
    limits_concurrency to: 1, key: "periodic", duration: 5.minutes, on_conflict: :discard

    def perform
      ids = Servers::Host.where(nightly_updates: true).distinct.pluck(:organization_id) |
            Servers::NightlyRun.status_running.pluck(:organization_id)
      Organizations::Organization.where(id: ids).find_each do |organization|
        Servers::Nightly::Advance.call(organization:)
      end
    end
  end
end
