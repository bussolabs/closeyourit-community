# frozen_string_literal: true

module Coworkers
  module Teams
    # The chart is a projection. A reporting line cannot reveal the name of an inaccessible role.
    class Chart < ApplicationService
      View = Data.define(:teams, :team_id, :name, :version, :can_manage, :projects, :roles, :work)
      Role = Data.define(:id, :name, :enabled, :supervisor_id, :projects, :can_edit, :depth)
      Work = Data.define(:id, :objective, :responsible_name, :reason, :project_id, :reserved)

      def initialize(account:, organization:, team_id: nil)
        @account = account
        @organization = organization
        @team_id = team_id
      end

      def call
        member = Connections::CoworkerMembership.internal(@organization).find_by!(account_id: @account&.id)
        @account = member.account
        @can_manage = Authorization::Resolver.new(account: @account, organization: @organization).can?("organization.manage")
        teams = Team.joins(:memberships).where(organization: @organization, connections_coworker_memberships: { membership: member })
                    .order(:name, :id).pluck(:id, :name, :hierarchy_version, "connections_coworker_memberships.id")
        return Result.ok(View.new([], nil, nil, nil, @can_manage, {}, [], [])) if teams.empty? && @team_id.nil?

        chosen = @team_id.nil? ? teams.first : teams.find { |id, *| id == @team_id }
        return Access.unavailable unless chosen

        @team_id, name, version, @member_id = chosen
        load_scope
        roles = visible_roles
        Result.ok(View.new(teams.map { |id, title, *| [ title, id ] }, @team_id, name, version, @can_manage, @projects, tree(roles), work(roles)))
      rescue ActiveRecord::RecordNotFound
        Access.unavailable
      end

      private

      def load_scope
        visible = Authorization::VisibleScope.new(account: @account, organization: @organization)
        links = Connections::CoworkerProject.where(team_id: @team_id)
        @projects = visible.projects.where(id: links.select(:project_id)).order(:key).pluck(:id, :key).to_h
        @grants = Connections::PuckProject.joins(:team_project).where(team_project_id: links.select(:id))
          .pluck(:puck_id, "connections_coworker_projects.project_id", :id).group_by(&:first)
          .transform_values { |rows| rows.to_h { |_, project_id, id| [ project_id, id ] } }
      end

      def visible_roles
        roles = Puck.where(organization: @organization, team_id: @team_id, visibility: "team").order(:name, :id)
        parents = Connections::PuckSupervisor.where(puck_id: roles.select(:id)).pluck(:puck_id, :supervisor_id).to_h
        rows = roles.pluck(:id, :name, :role_enabled).filter_map do |id, name, enabled|
          assigned = @grants.fetch(id, {}).keys
          projects = assigned & @projects.keys
          editable = @can_manage && projects.length == assigned.length
          next unless editable || (enabled && projects.any?)

          Role.new(id, name, enabled, parents[id], projects, editable, 0)
        end
        indexed = rows.index_by(&:id)
        indexed.transform_values do |row|
          next row unless row.supervisor_id

          parent = indexed[row.supervisor_id]
          row.with(supervisor_id: parent&.id, can_edit: row.can_edit && !!parent&.can_edit)
        end
      end

      def tree(roles)
        children = roles.values.group_by(&:supervisor_id)
        stack = children.fetch(nil, []).reverse
        order = []
        until stack.empty?
          role = stack.pop
          order << role
          children.fetch(role.id, []).reverse_each { |child| stack << child.with(depth: role.depth + 1) }
        end
        order
      end

      def work(roles)
        rows = Assignment.open_work.where(organization: @organization, account_id: @account.id, project_id: @projects.keys, puck_id: @grants.keys)
        rows.joins(:run).where(coworkers_runs: { account_id: @account.id }).order(:created_at, :id)
            .pluck(:id, :objective, :project_id, :puck_id, :responsible_puck_id, :handoff_reason, :status, "coworkers_runs.scope")
            .filter_map do |id, objective, project, source, contact, reason, status, scope|
          next unless scope["listed"] == true && scope["project_ids"] == [ project ]
          next unless scope.dig("role_grant", "member_id") == @member_id &&
                      scope.dig("role_grant", "grant_id") == @grants.fetch(source)[project] && @grants.fetch(source).key?(project)

          role = roles[contact || source] unless reason == "requester"
          name = role.name if role&.enabled && role.projects.include?(project)
          Work.new(id, objective, name || @account.name, name ? reason : "requester", project, status == "reserved")
        end
      end
    end
  end
end
