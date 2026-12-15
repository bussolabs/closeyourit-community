# frozen_string_literal: true

module Agents
  # CYRA-1427 — a trial release step just ended on a staging channel: the work waiting for production on that
  # repository is checked at once (Agents::Staging::WatchDeploy), instead of at the next periodic round.
  # The round still runs: this is a shortcut, never the only way a check happens.
  class StagingWatchJob < ApplicationJob
    queue_as :maintenance
    limits_concurrency to: 1, key: ->(id) { "staging_watch:#{id}" }, duration: 5.minutes, on_conflict: :discard

    def self.enqueue_for(repository)
      return unless repository&.staging_channel?

      watched(repository).limit(StagingProofJob::BATCH).pluck(:id).each { |id| perform_later(id) }
    end

    def self.watched(repository)
      Agents::Workflow.joins(:ticket)
                      .where(ticketing_tickets: { project_id: repository.project_id })
                      .where.not(closer_staging_verified_at: nil)
                      .where(blocked_at: nil, cancelled_at: nil, completed_at: nil,
                             closer_production_started_at: nil, closer_production_completed_at: nil)
                      .order(:closer_staging_verified_at, :id)
    end

    def perform(workflow_id)
      workflow = Agents::Workflow.find_by(id: workflow_id)
      Agents::Staging::WatchDeploy.call(workflow:) if workflow
    end
  end
end
