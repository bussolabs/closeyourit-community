# frozen_string_literal: true

module Ai
  # Tokens one organization spent on AI in one calendar month (CYRA-914), for the monthly cap.
  # `tokens_reserved` holds what calls still running set aside (Ai::TokenBudget, CYRA-1125), apart
  # from `tokens`, which stays the real usage people see.
  class UsageMonth < ApplicationRecord
    self.table_name = "ai_usage_months"

    belongs_to :organization, class_name: "Organizations::Organization"
  end
end
