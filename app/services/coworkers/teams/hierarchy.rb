# frozen_string_literal: true

module Coworkers
  module Teams
    # Called only by Manage after checking membership, management permission and the team row lock.
    module Hierarchy
      Conflict = Class.new(StandardError)
      Cycle = Class.new(StandardError)

      private

      def change_hierarchy
        check_version!
        source = role
        authorize_role!(source)
        if @action == :enable
          source.update!(role_enabled: true)
        else
          raise Conflict unless source.role_enabled?

          change_line(source)
        end
        @team.increment!(:hierarchy_version)
        source
      end

      def check_version!
        expected = @attributes[:expected_version]
        return if expected.nil? && @action != :report_to
        raise Conflict unless expected.to_s == @team.hierarchy_version.to_s
      end

      def change_line(source)
        line = Connections::PuckSupervisor.find_by(puck_id: source.id)
        authorize_role!(line.supervisor) if line
        id = @attributes.fetch(:supervisor_id) { line&.supervisor_id }
        manager = supervisor(source, id) unless id.nil? || id == ""
        if @action == :disable
          suspend(source, manager)
          line&.destroy!
        elsif manager
          (line || Connections::PuckSupervisor.new(puck: source)).update!(supervisor: manager)
        else
          line&.destroy!
        end
      end

      def supervisor(source, id)
        raise ActiveRecord::RecordNotFound unless id.is_a?(String)

        target = @team.roles.where(organization: @organization, role_enabled: true).find(id)
        authorize_role!(target)
        raise Cycle if Connections::PuckSupervisor.circular?(@team, source.id, target.id)
        raise Manage::Denied unless (projects_of(source) - projects_of(target)).empty?

        target
      end

      def authorize_role!(puck)
        raise Manage::Denied unless (projects_of(puck) - allowed_projects).empty?
      end

      def projects_of(puck)
        @role_projects ||= Connections::PuckProject.joins(:team_project)
          .where(connections_coworker_projects: { team_id: @team.id })
          .pluck(:puck_id, "connections_coworker_projects.project_id").group_by(&:first).transform_values { |rows| rows.map(&:last) }
        @role_projects.fetch(puck.id, [])
      end

      def allowed_projects
        @allowed_projects ||= @team.links.where(project_id: visible_projects.select(:id)).pluck(:project_id)
      end

      def grant(puck, target)
        parent = Connections::PuckSupervisor.find_by(puck_id: puck.id)
        raise Manage::Denied if parent && !target.grants.exists?(puck_id: parent.supervisor_id)

        puck.grants.find_or_create_by!(team_project: target)
      end

      def revoke(puck, target)
        # Revocation must always be possible. Drop invalid reporting lines instead of widening access.
        target.grants.find_by!(puck_id: puck.id).destroy!.tap do
          Connections::PuckSupervisor.where(supervisor_id: puck.id, puck_id: target.grants.select(:puck_id)).delete_all
          return_work(target.project_id, puck.id)
        end
      end

      def return_work(project_id, contacts)
        work = Assignment.open_work.where(organization_id: @organization.id, project_id:, responsible_puck_id: contacts)
        handoff(work.order(:id).lock.pluck(:id), nil)
      end

      def suspend(source, manager)
        reports = Connections::PuckSupervisor.where(supervisor_id: source.id)
        @team.roles.where(id: reports.select(:puck_id)).each do |report|
          authorize_role!(report)
          raise Manage::Denied if manager && (projects_of(report) - projects_of(manager)).any?
        end
        manager ? reports.update_all(supervisor_id: manager.id, updated_at: Time.current) : reports.delete_all
        transfer_work(source, manager)
        source.update!(role_enabled: false)
      end

      def transfer_work(source, manager)
        work = Assignment.open_work.where(organization_id: @organization.id)
        affected = work.where(responsible_puck_id: source.id).or(work.where(puck_id: source.id, handoff_reason: nil))
        rows = affected.order(:id).lock.to_a
        raise Conflict if rows.any? { |record| !record.waiting? }

        projects = rows.map(&:project_id)
        raise Manage::Denied unless (projects - allowed_projects).empty?
        raise Manage::Denied if manager && (projects - projects_of(manager)).any?

        handoff(rows.map(&:id), manager)
      end

      def handoff(ids, manager)
        # Follow-up only. The original run, grant, approval and executor remain untouched.
        Assignment.where(id: ids).update_all(responsible_puck_id: manager&.id, reassigned_by_id: @membership.account_id,
          reassigned_at: Time.current, handoff_reason: manager ? "supervisor" : "requester", updated_at: Time.current)
      end
    end
  end
end
