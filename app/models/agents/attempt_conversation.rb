# frozen_string_literal: true

module Agents
  # CYAU-283 — the redacted conversation of one attempt, replaced whole on every upload from the machine.
  class AttemptConversation < ApplicationRecord
    RETENTION = 30.days
    MAX_BYTES = 5.megabytes

    belongs_to :attempt, class_name: "Agents::Attempt"

    self.filter_attributes += [ :messages ]
    scope :visible, -> { where(created_at: RETENTION.ago..) }
  end
end
