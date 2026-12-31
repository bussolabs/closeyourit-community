# frozen_string_literal: true

module Coworkers
  module Teams
    # The caller supplies a server-side mandate. This is a read ceiling, never approval for an action.
    module Scope
      def self.capture(account:, organization:, puck:, parent:, project_id:, mandate:)
        stored = { "listed" => true, "project_ids" => [], "group_ids" => [], "full_access" => false }
        return stored unless includes?(mandate, project_id)
        return stored if parent && !parent_allows?(parent.id, account, organization, project_id, [])

        grant = current_grant(account, organization, puck, project_id)
        return stored unless grant

        stored.merge("project_ids" => [ project_id ], "role_grant" => grant, "parent_id" => parent&.id)
      end

      def self.snapshot(run)
        ApplicationRecord.uncached do
          current = Run.includes(:account, :puck).find_by(id: run.id, puck_id: run.puck_id, account_id: run.account_id)
          checked(current, [])
        end
      end

      def self.checked(run, ancestors)
        return Authorization::ScopeSnapshot.new(project_ids: [], group_ids: [], full_access: false, reduced: true) unless run

        ids = run.scope["project_ids"]
        allowed = ids.is_a?(Array) && ids.length == 1 && valid?(run, ids.first, ancestors)
        Authorization::ScopeSnapshot.new(project_ids: allowed ? ids : [], group_ids: [], full_access: false, reduced: !allowed)
      end

      def self.valid?(run, project_id, ancestors)
        return false unless run.account && includes?(run.scope, project_id)
        return false unless run.scope["parent_id"] == run.parent_run_id

        organization = run.puck.organization
        grant = current_grant(run.account, organization, run.puck, project_id)
        return false unless grant && grant == run.scope["role_grant"]
        return true unless run.parent_run_id

        parent_allows?(run.parent_run_id, run.account, organization, project_id, ancestors + [ run.id ])
      end

      def self.includes?(mandate, project_id)
        mandate.is_a?(Hash) && mandate["listed"] == true && project_id.is_a?(String) &&
          mandate["project_ids"].is_a?(Array) && mandate["project_ids"].include?(project_id)
      end

      def self.current_grant(account, organization, puck, project_id)
        access = Access.call(account:, organization:, team_id: puck.team_id)
        return if access.err?

        role = access.value.roles[puck.id]
        return unless role && role.grants.key?(project_id)

        { "member_id" => access.value.membership_id, "grant_id" => role.grants.fetch(project_id), "version" => role.version }
      end

      def self.parent_allows?(id, account, organization, project_id, ancestors)
        return false if ancestors.include?(id)

        parent = Run.includes(:puck).find_by(id:, account:, stop_requested: false)
        return false unless parent && parent.puck.organization_id == organization.id

        live = parent.puck.team_role? ? checked(parent, ancestors) : Coworkers::Scope.snapshot(parent)
        live.project_ids.include?(project_id)
      end
      private_class_method :checked, :valid?, :includes?, :current_grant, :parent_allows?
    end
  end
end
