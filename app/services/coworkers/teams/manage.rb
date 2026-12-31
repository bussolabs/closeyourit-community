# frozen_string_literal: true

module Coworkers
  module Teams
    # Administrative commands never adopt an existing Puck or grant the actor project access.
    class Manage < ApplicationService
      include Hierarchy
      Denied = Class.new(StandardError)

      def initialize(account:, organization:, action:, team_id: nil, **attributes)
        @account = account
        @organization = organization
        @action = action
        @team_id = team_id
        @attributes = attributes
      end

      def call
        ApplicationRecord.transaction(requires_new: true) do
          @membership = members.lock.find_by(account_id: @account&.id)
          raise Denied unless @membership && manager?(@membership)

          Result.ok(@action == :create ? create_team : change_team)
        end
      rescue Hierarchy::Cycle
        Result.err(AppError.new("Circular reporting line", code: "R422-COWORKERS-006"))
      rescue Hierarchy::Conflict
        Result.err(AppError.new("Team changed or work already reserved", code: "R409-COWORKERS-006", status: :conflict))
      rescue Denied
        forbidden
      rescue ActiveRecord::RecordNotFound
        Access.unavailable
      rescue ActiveRecord::RecordInvalid, ActiveRecord::RecordNotUnique, KeyError, ArgumentError
        Result.err(AppError.new("Invalid team change", code: "R422-COWORKERS-005"))
      end

      private

      def members = Connections::CoworkerMembership.internal(@organization)

      def manager?(member)
        Authorization::Resolver.new(account: member.account, organization: @organization).can?("organization.manage")
      end

      def forbidden
        Result.err(AppError.new("Team management denied", code: "R403-COWORKERS-003", status: :forbidden))
      end

      def create_team
        name = @attributes.fetch(:name)
        raise ArgumentError unless name.is_a?(String)

        # Concurrent retries from the same actor serialize on the organization membership.
        own = Team.where(organization: @organization, created_by: @membership.account)
        existing = own.joins(:memberships).find_by(name:, connections_coworker_memberships: { membership_id: @membership.id })
        return existing if existing

        team = Team.create!(organization: @organization, created_by: @membership.account, name:)
        team.memberships.create!(membership: @membership)
        team
      end

      def change_team
        raise ActiveRecord::RecordNotFound unless @team_id.is_a?(String)

        @team = Team.where(organization: @organization).lock.find(@team_id)
        return recover if @action == :recover

        @team.memberships.find_by!(membership: @membership)
        case @action
        when :add_member then @team.memberships.find_or_create_by!(membership: target_member)
        when :remove_member then remove_member
        when :add_role then add_role
        when :report_to, :disable, :enable then change_hierarchy
        when :link, :unlink, :grant, :revoke then change_access
        else raise ArgumentError
        end
      end

      def change_access
        record = case @action
        when :link then link_project
        when :unlink then unlink
        when :grant then grant(role, link)
        when :revoke then revoke(role, link)
        end
        @team.increment!(:hierarchy_version) if record.destroyed? || record.previously_new_record?
        record
      end

      def link_project
        added = @team.links.find_or_create_by!(project: project)
        # The page gives a project to the whole team. The API still grants one role at a time.
        if @attributes[:share] == true && added.previously_new_record?
          roles = @team.roles.where(organization: @organization, role_enabled: true).ids
          added.grants.insert_all!(roles.map { |puck_id| { puck_id: } }) if roles.any?
        end
        added
      end

      def unlink
        # A delayed DELETE may only revoke the original link, never its replacement.
        target = if @attributes.key?(:link_id)
          @team.links.where(project_id: visible_projects.select(:id)).find(identifier(:link_id))
        else
          link
        end
        return_work(target.project_id, @team.roles.select(:id))
        target.destroy!
      end

      def remove_member
        target = target_member
        # A second manager must perform the removal. This also serializes competing removals.
        raise Denied if target == @membership

        @team.memberships.find_by!(membership: target).destroy!
      end

      # Explicitly restore a manager after an organization departure. No project grants are issued.
      def recover
        raise Denied unless @membership.owner?

        target = target_member
        raise Denied unless manager?(target)

        @team.memberships.find_or_create_by!(membership: target)
      end

      def add_role
        check_version!
        ids = @attributes.fetch(:project_ids, [])
        raise ArgumentError unless ids.is_a?(Array) && ids.all? { |id| id.is_a?(String) }
        links = @team.links.where(project_id: visible_projects.where(id: ids).select(:id)).pluck(:id, :project_id)
        raise ActiveRecord::RecordNotFound unless links.map(&:last).sort == ids.uniq.sort

        puck = @team.roles.create!(organization: @organization, visibility: "team", role_enabled: true, account: @membership.account,
                                   name: @attributes.fetch(:name), instructions: @attributes.fetch(:instructions))
        puck.grants.insert_all!(links.map { |link_id, _| { team_project_id: link_id } }) if links.any?
        @team.increment!(:hierarchy_version)
        puck
      end

      def identifier(key)
        value = @attributes.fetch(key)
        raise ActiveRecord::RecordNotFound unless value.is_a?(String)

        value
      end

      def role = @team.roles.where(organization: @organization).find(identifier(:puck_id))
      def target_member = members.find_by!(account_id: identifier(:account_id))
      def link = @team.links.find_by!(project: project)

      def visible_projects = Authorization::VisibleScope.new(account: @membership.account, organization: @organization).projects
      def project = visible_projects.find(identifier(:project_id))
    end
  end
end
