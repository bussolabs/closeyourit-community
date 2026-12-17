# frozen_string_literal: true

module Ses
  class Event < ApplicationRecord
    self.table_name = "ses_events"

    scope :recent_failures, -> { where.not(outcome: "Delivery").order(occurred_at: :desc).limit(10) }
  end
end
