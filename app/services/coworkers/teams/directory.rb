# frozen_string_literal: true

module Coworkers
  module Teams
    # Lists only link identities and visible project IDs. Role and membership details stay private.
    class Directory < ApplicationService
      Page = Data.define(:rows, :meta)
      SIZE = 20

      def initialize(account:, organization:, page:)
        @account = account
        @organization = organization
        @page = page.clamp(1, 100_000)
      end

      def call
        teams = visible_teams.offset((@page - 1) * SIZE).limit(SIZE + 1).pluck(:id, :name)
        links = projects(teams.first(SIZE).map(&:first))
        rows = teams.first(SIZE).map { |id, name| { id:, name:, projects: links.fetch(id, []) } }
        Result.ok(Page.new(rows, { page: @page, more: teams.size > SIZE }))
      end

      private

      def visible_teams
        members = Connections::CoworkerMembership.internal(@organization).where(account_id: @account.id)
        ids = Connections::CoworkerMembership.where(membership_id: members.select(:id)).select(:team_id)
        Team.where(organization: @organization, id: ids).order(:name, :id)
      end

      def projects(team_ids)
        visible = Authorization::VisibleScope.new(account: @account, organization: @organization)
        links = Connections::CoworkerProject.where(team_id: team_ids, project_id: visible.projects.select(:id))
        links.order(:id).pluck(:team_id, :id, :project_id).each_with_object({}) do |(team_id, id, project_id), result|
          (result[team_id] ||= []) << { id:, project_id: }
        end
      end
    end
  end
end
