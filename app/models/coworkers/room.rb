# frozen_string_literal: true

module Coworkers
  class Room < ApplicationRecord
    belongs_to :organization, class_name: "Organizations::Organization", inverse_of: false
    has_one :conversation, as: :contextable, class_name: "Chat::Conversation", dependent: :destroy, inverse_of: :contextable
    has_many :favorites, class_name: "Connections::CoworkerFavorite", foreign_key: :room_id, inverse_of: :room,
             dependent: :delete_all
  end
end
