# frozen_string_literal: true

module Servers
  # One server in one night of security updates, with its outcome. CYRA-1460
  # A stopped run without an action means the server was never touched: the check before failed.
  class NightlyRun < ApplicationRecord
    REASONS = %w[host_unreachable services_failed containers_down sites_down updates_failed updates_unfinished].freeze

    belongs_to :organization, class_name: "Organizations::Organization"
    belongs_to :host, class_name: "Servers::Host", inverse_of: :nightly_runs
    belongs_to :action, class_name: "Servers::Action", optional: true

    enum :status, { running: 0, succeeded: 1, stopped: 2 }, prefix: true

    validates :night, presence: true, uniqueness: { scope: :host_id }
    validates :reason, inclusion: { in: REASONS }, if: :status_stopped?
  end
end
