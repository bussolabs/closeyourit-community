# frozen_string_literal: true

module Coworkers
  module Teams
    # A projection for a single person. Never expose the unfiltered team or run associations.
    class Access < ApplicationService
      View = Data.define(:team_id, :name, :membership_id, :project_ids, :roles)
      Role = Data.define(:name, :version, :grants)

      def self.unavailable
        Result.err(AppError.new("Team resource unavailable", code: "R404-COWORKERS-003", status: :not_found))
      end

      def initialize(account:, organization:, team_id:)
        @account = account
        @organization = organization
        @team_id = team_id
      end

      def call
        return self.class.unavailable unless @team_id.is_a?(String) && @account && @organization

        member = Connections::CoworkerMembership.internal(@organization).find_by!(account_id: @account.id)
        team = Team.where(organization: @organization).find(@team_id)
        membership = team.memberships.find_by!(membership: member)
        visible = Authorization::VisibleScope.new(account: member.account, organization: @organization)
        links = team.links.where(project_id: visible.projects.select(:id)).pluck(:id, :project_id).to_h
        Result.ok(View.new(team.id, team.name, membership.id, links.values, roles(team, links)))
      rescue ActiveRecord::RecordNotFound
        self.class.unavailable
      end

      private

      def roles(team, links)
        enabled = team.roles.where(organization: @organization, role_enabled: true, visibility: "team")
        grants = Connections::PuckProject.where(team_project_id: links.keys, puck_id: enabled.select(:id))
        rows = grants.joins(:puck).pluck(:puck_id, :team_project_id, :id, "coworkers_puckies.name", "coworkers_puckies.lock_version")
        rows.each_with_object({}) do |(puck_id, link_id, grant_id, name, version), result|
          role = result[puck_id] ||= Role.new(name, version, {})
          role.grants[links.fetch(link_id)] = grant_id
        end
      end
    end
  end
end
