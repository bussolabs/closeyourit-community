# frozen_string_literal: true

module Coworkers
  class RoomEvent < ApplicationRecord
    belongs_to :message, class_name: "Chat::Message", inverse_of: false
    scope :pending, -> { where(accepted_at: nil, withdrawn_at: nil) }

    def channel = routing == "direct" ? "puck-#{recipient_id}" : "team-#{team_id}"

    def envelope
      { event_id: id, message_id:, recipient_id: }
    end
  end
end
