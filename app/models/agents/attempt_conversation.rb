# frozen_string_literal: true

module Agents
  # CYAU-283 — the redacted conversation of one attempt, replaced whole on every upload from the machine.
  class AttemptConversation < ApplicationRecord
    RETENTION = 30.days

    self.filter_attributes += [ :messages ]
  end
end
