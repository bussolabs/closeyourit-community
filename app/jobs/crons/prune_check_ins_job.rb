# frozen_string_literal: true

module Crons
  # Nightly prune of check-ins older than RETENTION. Each monitor always keeps the latest
  # Crons::IncidentHistory::WINDOW rows, so a quiet job still shows its history (CYRA-1234).
  class PruneCheckInsJob < ApplicationJob
    queue_as :batch

    RETENTION = 90.days

    def perform(now = Time.current)
      cutoff = now - RETENTION
      Crons::CheckIn.where(checked_in_at: ...cutoff).distinct.pluck(:monitor_id).each do |monitor_id|
        prune_monitor(monitor_id, cutoff)
      end
    end

    private

    def prune_monitor(monitor_id, cutoff)
      scope = Crons::CheckIn.where(monitor_id: monitor_id)
      oldest_kept = scope.order(checked_in_at: :desc).offset(Crons::IncidentHistory::WINDOW - 1).pick(:checked_in_at)
      return if oldest_kept.nil?

      scope.where(checked_in_at: ...[ cutoff, oldest_kept ].min).in_batches(&:delete_all)
    end
  end
end
