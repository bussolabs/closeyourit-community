# frozen_string_literal: true

module Agents
  # CYRA-1196 — every minute, the releases still watched are checked for new production errors.
  class ReleaseWatchJob < ApplicationJob
    queue_as :maintenance
    limits_concurrency to: 1, key: "release_watch", duration: 5.minutes, on_conflict: :discard

    def perform
      Agents::Workflows::ReleaseWatch.call
    end
  end
end
