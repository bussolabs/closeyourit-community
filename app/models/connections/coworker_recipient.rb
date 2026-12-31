# frozen_string_literal: true

module Connections
  class CoworkerRecipient < ApplicationRecord
    belongs_to :message, class_name: "Chat::Message", inverse_of: false
    belongs_to :team_membership, class_name: "Connections::CoworkerMembership", inverse_of: false
  end
end
