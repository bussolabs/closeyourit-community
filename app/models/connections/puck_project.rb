# frozen_string_literal: true

module Connections
  class PuckProject < ApplicationRecord
    belongs_to :puck, class_name: "Coworkers::Puck", inverse_of: :grants
    belongs_to :team_project, class_name: "Connections::CoworkerProject", inverse_of: :grants
    has_one :project, through: :team_project

    validates :team_project_id, uniqueness: { scope: :puck_id }
    validate :same_team

    private

    def same_team
      errors.add(:team_project, :invalid) unless puck && team_project && puck.team_id == team_project.team_id
    end
  end
end
