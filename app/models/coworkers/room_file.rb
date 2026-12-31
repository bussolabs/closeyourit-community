# frozen_string_literal: true

module Coworkers
  class RoomFile < ApplicationRecord
    METADATA = %i[id message_id filename content_type byte_size position digest].freeze
    self.filter_attributes += %i[payload filename digest]

    belongs_to :message, class_name: "Chat::Message", inverse_of: :room_files
    # What the director and the leads can read.
    scope :readable, -> { where.not("content_type LIKE 'video/%'") }
    validates :filename, :content_type, :digest, presence: true

    def signature
      [ filename, content_type, byte_size, digest ]
    end
  end
end
