# frozen_string_literal: true

module Coworkers
  module Assignments
    # API access is narrower than team visibility. Only the requester can read or withdraw an assignment.
    class Access
      def initialize(organization:, account:, puck:)
        @organization = organization
        @account = account
        @puck = puck
      end

      def records
        return Assignment.none unless Connections::CoworkerMembership.internal(@organization).exists?(account_id: @account.id)
        return role_records if @puck.team_role?

        visible = Authorization::VisibleScope.new(account: @account, organization: @organization)
        puck = visible.coworker_puckies.find_by(id: @puck.id)
        return Assignment.none unless puck

        scope = Scope.capture(account: @account, organization: @organization, puck:)
        owned.where(project_id: scope.fetch("project_ids"), run_id: permitted_runs(puck))
      end

      private

      def owned
        Assignment.where(organization_id: @organization.id, account_id: @account.id, puck_id: @puck.id)
      end

      def role_records
        access = Teams::Access.call(organization: @organization, account: @account, team_id: @puck.team_id)
        role = access.value.roles[@puck.id] if access.ok?
        raise ActiveRecord::RecordNotFound unless role

        runs = permitted_runs(@puck).where(account_id: @account.id)
        # Match the entire grant in bulk. An unlink and relink changes the grant ID even on the same project.
        direct = runs.where(parent_run_id: nil).where(<<~SQL.squish, access.value.membership_id, role.version, role.grants.to_json)
          coworkers_runs.scope ->> 'parent_id' IS NULL AND
          coworkers_runs.scope -> 'project_ids' = jsonb_build_array(coworkers_assignments.project_id::text) AND
          coworkers_runs.scope -> 'role_grant' = jsonb_build_object(
            'member_id', ?::text, 'version', ?::integer, 'grant_id', ?::jsonb ->> coworkers_assignments.project_id::text
          )
        SQL
        owned.where(project_id: role.grants.keys, run_id: direct)
      end

      # Intersect the live set above with the original run ceiling before pagination.
      def permitted_runs(puck)
        puck.runs.select(:id).where(<<~SQL.squish)
          coworkers_runs.scope @> jsonb_build_object(
            'listed', TRUE, 'project_ids', jsonb_build_array(coworkers_assignments.project_id::text)
          )
        SQL
      end
    end
  end
end
