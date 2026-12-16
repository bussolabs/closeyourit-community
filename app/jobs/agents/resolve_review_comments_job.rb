# frozen_string_literal: true

module Agents
  # CYRA-1136 — after an accepted autopilot delivery, resolves on GitHub the review threads it addressed.
  # A GitHub outage raises a transient error and ApplicationJob retries it; the delivery stays valid.
  class ResolveReviewCommentsJob < ApplicationJob
    queue_as :maintenance

    def perform(attempt_id)
      Agents::ReviewComments::Resolve.call(attempt_id:)
    end
  end
end
