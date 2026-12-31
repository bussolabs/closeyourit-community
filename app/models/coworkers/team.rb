# frozen_string_literal: true

module Coworkers
  # A work assignment must never grant the person's account additional project access.
  class Team < ApplicationRecord
    belongs_to :organization, class_name: "Organizations::Organization", inverse_of: false
    belongs_to :created_by, class_name: "Accounts::Account", inverse_of: false

    has_many :roles, class_name: "Coworkers::Puck", foreign_key: :team_id, inverse_of: :team, dependent: :restrict_with_exception
    has_many :memberships, class_name: "Connections::CoworkerMembership", foreign_key: :team_id, inverse_of: :team, dependent: :delete_all
    has_many :members, through: :memberships, source: :account
    has_many :links, class_name: "Connections::CoworkerProject", foreign_key: :team_id, inverse_of: :team, dependent: :delete_all
    has_many :projects, through: :links, source: :project

    normalizes :name, with: ->(name) { name.strip }
    validates :name, presence: true, length: { maximum: 80 }, uniqueness: { scope: :organization_id }
    validate :creator_is_internal, on: :create
    validates :organization_id, comparison: { equal_to: :organization_id_in_database }, on: :update

    private

    def creator_is_internal
      errors.add(:created_by, :invalid) unless Connections::CoworkerMembership.internal(organization).exists?(account: created_by)
    end
  end
end
