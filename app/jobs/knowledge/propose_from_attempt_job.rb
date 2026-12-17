# frozen_string_literal: true

module Knowledge
  # CYAU-286 — after an approved attempt, proposes what the agent learned for the knowledge base inbox
  # (Knowledge::ProposeFromAttempt). Best-effort: an AI server that stays down loses the proposal, not
  # the work. Idempotent: a second run on the same attempt finds the proposal and stops.
  class ProposeFromAttemptJob < ApplicationJob
    queue_as :knowledge_review

    retry_on TransientFailure, wait: :polynomially_longer, attempts: 3 do |job, error|
      Rails.logger.warn("[knowledge-proposal] abandoned #{job.arguments.first[:attempt_id]}: #{error.try(:code) || error.class}")
    end

    def perform(attempt_id:)
      attempt = ::Agents::Attempt.find_by(id: attempt_id)
      return if attempt.nil?

      Current.organization = attempt.organization # runs with this organization's AI settings
      result = Knowledge::ProposeFromAttempt.call(attempt:)
      raise result.error if result.err?
    end
  end
end
