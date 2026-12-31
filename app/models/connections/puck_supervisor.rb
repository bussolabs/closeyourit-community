# frozen_string_literal: true

module Connections
  class PuckSupervisor < ApplicationRecord
    belongs_to :puck, class_name: "Coworkers::Puck", inverse_of: false
    belongs_to :supervisor, class_name: "Coworkers::Puck", inverse_of: false

    validates :puck_id, uniqueness: true
    validate :valid_line

    def self.circular?(team, puck_id, supervisor_id)
      parents = where(puck_id: team.roles.select(:id)).pluck(:puck_id, :supervisor_id).to_h
      visited = Set.new([ puck_id ])
      while supervisor_id
        return true unless visited.add?(supervisor_id)

        supervisor_id = parents[supervisor_id]
      end
      false
    end

    private

    def valid_line
      return errors.add(:supervisor, :invalid) unless puck&.team_id && supervisor&.team_id == puck.team_id

      team = Coworkers::Team.lock.find(puck.team_id)
      ids = team.roles.where(organization_id: team.organization_id, role_enabled: true, id: [ puck_id, supervisor_id ])
      errors.add(:supervisor, :invalid) if ids.count != 2 || self.class.circular?(team, puck_id, supervisor_id)
    end
  end
end
