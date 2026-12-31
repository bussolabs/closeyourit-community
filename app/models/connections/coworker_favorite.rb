# frozen_string_literal: true

module Connections
  class CoworkerFavorite < ApplicationRecord
    belongs_to :room, class_name: "Coworkers::Room", inverse_of: :favorites
    belongs_to :membership, class_name: "Connections::Membership", inverse_of: false
    belongs_to :team_membership, class_name: "Connections::CoworkerMembership", optional: true, inverse_of: false
  end
end
