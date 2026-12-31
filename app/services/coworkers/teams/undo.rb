# frozen_string_literal: true

module Coworkers
  module Teams
    # Takes back a team the director opened, as long as nobody has built on it.
    class Undo < ApplicationService
      def initialize(account:, organization:, change_id:)
        @account = account
        @organization = organization
        @change_id = change_id
      end

      def call
        TeamChange.transaction(requires_new: true) do
          change = TeamChange.where(organization: @organization, account: @account).where.not(status: "refused").lock.find(@change_id)
          raise ActiveRecord::RecordNotFound unless manager?
          next Result.ok(change) if change.status == "undone"

          team = Team.where(organization: @organization).lock.find_by(id: change.team_id)
          next conflict unless team && untouched?(team, change)

          team.roles.each(&:destroy!)
          team.reload.destroy!
          change.update!(status: "undone", undone_at: Time.current, undone_by_id: @account.id)
          Result.ok(change)
        end
      rescue ActiveRecord::RecordNotFound
        Result.err(AppError.new("Change unavailable", code: "R404-COWORKERS-042", status: :not_found))
      rescue ActiveRecord::InvalidForeignKey, ActiveRecord::DeleteRestrictionError
        conflict
      end

      private

      def manager? = Authorization::Resolver.new(account: @account, organization: @organization).can?("organization.manage")

      # Adding the lead was the first and only version. Every later change to projects or roles raises it.
      def untouched?(team, change)
        team.hierarchy_version == 1 && team.roles.ids == [ change.puck_id ] && team.memberships.one? &&
          !Room.exists?(organization: @organization, team_id: team.id)
      end

      def conflict
        Result.err(AppError.new("Team already changed", code: "R409-COWORKERS-042", status: :conflict))
      end
    end
  end
end
