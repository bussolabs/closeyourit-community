# frozen_string_literal: true

module Connections
  class CoworkerProject < ApplicationRecord
    belongs_to :team, class_name: "Coworkers::Team", inverse_of: :links
    belongs_to :project, class_name: "Projects::Project", inverse_of: false
    has_many :grants, class_name: "Connections::PuckProject", foreign_key: :team_project_id, inverse_of: :team_project, dependent: :delete_all

    validates :project_id, uniqueness: { scope: :team_id }
    validate :same_organization

    private

    def same_organization
      errors.add(:project, :invalid) unless team && project && team.organization_id == project.organization_id
    end
  end
end
