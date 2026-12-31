# frozen_string_literal: true

module Coworkers
  class KnowledgeEntry < ApplicationRecord
    self.filter_attributes += %i[title body source author_name reviewer_name review_note]
    attr_readonly :title, :body, :source, :organization_id, :team_id, :project_id, :team_project_id, :author_id,
                  :author_membership_id, :author_name, :author_puck_id, :source_run_id, :source_attempt_id, :external, :previous_id, :topic_id, :version

    validates :title, presence: true, length: { maximum: 120 }
    validates :source, presence: true, length: { maximum: 240 }
    validates :body, presence: true, length: { maximum: 2000 }

    scope :current, -> { where(status: "active") }

    # What a team follows on one project: its shared rules and the decisions of the link it has today.
    def self.followed_by(team_id:, project_id:)
      link_id = Connections::CoworkerProject.where(team_id:, project_id:).pick(:id)
      current.where(team_id:, project_id: nil).or(current.where(team_id:, project_id:, team_project_id: link_id || []))
             .order(reviewed_at: :desc, id: :desc).limit(Knowledge::Brief::LIMIT)
    end

    def self.matching(query)
      return all if query.empty?

      pattern = "%#{sanitize_sql_like(query)}%"
      where("title ILIKE ? OR body ILIKE ? OR source ILIKE ?", pattern, pattern, pattern)
    end
  end
end
