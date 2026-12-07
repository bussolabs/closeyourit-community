# frozen_string_literal: true

module Agents
  # CYRA-1395 — the set-aside deliveries of a project that released since start over (config/recurring.yml).
  class ResumeSetAsideAfterReleaseJob < ApplicationJob
    queue_as :maintenance

    # The argument of the jobs enqueued by v0.275.2, one per release, is ignored: they run the same sweep.
    def perform(_project_id = nil)
      Agents::Workflows::ResumeSetAsideAfterRelease.call
    end
  end
end
