# frozen_string_literal: true

module Connections
  class CoworkerMembership < ApplicationRecord
    belongs_to :team, class_name: "Coworkers::Team", inverse_of: :memberships
    belongs_to :membership, class_name: "Connections::Membership", inverse_of: false
    has_one :account, through: :membership

    validates :membership_id, uniqueness: { scope: :team_id }
    validate :internal_membership

    def self.internal(organization)
      Membership.where(organization:).where.not(role: :customer).joins(:account).merge(Accounts::Account.human)
    end

    private

    def internal_membership
      errors.add(:membership, :invalid) unless team && self.class.internal(team.organization).exists?(id: membership_id)
    end
  end
end
