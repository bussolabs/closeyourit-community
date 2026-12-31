# frozen_string_literal: true

module Member
  class CoworkerHierarchyController < BaseController
    include CoworkerScoped
    permission_not_required "Chart checks active team membership and visible grants", only: :show
    before_action :require_local_member
    before_action :require_manager, only: :update

    def show
      return show_all if params[:view] == "all"

      result = Coworkers::Teams::Chart.call(account: Current.account, organization: Current.organization, team_id: params[:team_id])
      return head :not_found if result.err?

      @puckies = visible.coworker_puckies.order(:name).to_a
      @chart = result.value
      @available = @chart.can_manage && @chart.team_id ? visible.projects.where.not(id: @chart.projects.keys).order(:key).pluck(:name, :id) : []
      @view = reading_order
      @roles = @chart.roles.index_by(&:id)
      @rows = @view == "tree" ? @chart.roles : @chart.roles.sort_by { |role| role.name.downcase }
    end

    def update
      command = params[:command].presence_in(%w[create link unlink add_role report_to disable enable])
      return head :unprocessable_content unless command && params[:confirm] == "1"
      return head :unprocessable_content unless command == "create" || params[:expected_version].present?

      attributes = changes(command)
      return head :unprocessable_content unless attributes

      result = Coworkers::Teams::Manage.call(account: Current.account, organization: Current.organization, team_id: params[:team_id],
                                             action: command.to_sym, expected_version: params[:expected_version], **attributes)
      return head :not_found if result.err? && result.error.status == :not_found

      team_id = command == "create" && result.ok? ? result.value.id : params[:team_id]
      destination = destination_for(team_id.presence)
      if result.ok?
        redirect_to destination, status: :see_other, notice: t("member.coworker_hierarchy.saved.#{command}")
      else
        redirect_to destination, status: :see_other, alert: error_message(result.error.code)
      end
    end

    private

    # Every team of the person under the director (CYRA-1510).
    def show_all
      entries = helpers.local_coworker_entries
      people = Coworkers::Office::Crew.new(entries:, account: Current.account, organization: Current.organization).people
      @director = people.find { |person| person.id == "director" }
      @teams = entries.select(&:team?)
      @reports = chart_reports(entries, people)
      @levels = 1 + chart_depth(@teams.map(&:team_id))
      @project_ids = Connections::CoworkerProject.where(team_id: @teams.map(&:team_id), project_id: visible.projects.select(:id))
                                                 .pluck(:team_id, :project_id).group_by(&:first)
      @view = "all"
      @back = "projects"
      render :all
    end

    # Who stands under whom: a lead hangs from the team, everyone else from their supervisor.
    def chart_reports(entries, people)
      channels = people.index_by(&:channel)
      members = entries.select { |entry| entry.puck_id && entry.team_id }
      # Without a project a Puck has no chat, but who manages the organization still sees its place, as in Teams::Chart.
      unassigned = !helpers.can?("organization.manage") ? [] : Coworkers::Puck.where(team_id: @teams.map(&:team_id), role_enabled: true).where.missing(:grants).order(:name).to_a
      ids = members.map(&:puck_id) + unassigned.map(&:id)
      supervisors = Connections::PuckSupervisor.where(puck_id: ids, supervisor_id: ids).pluck(:puck_id, :supervisor_id).to_h
      reports = members.group_by { |entry| supervisors[entry.puck_id] || entry.team_id }
                        .transform_values { |rows| rows.map { |entry| channels.fetch(entry.channel) } }
      unassigned.each do |puck|
        (reports[supervisors[puck.id] || puck.team_id] ||= []) <<
          Coworkers::Office::Crew::Person.new(id: puck.id, name: puck.name, team: puck.team_id, channel: nil, state: nil, task: nil, last_at: nil)
      end
      reports
    end

    def chart_depth(ids)
      ids.empty? ? 0 : 1 + chart_depth(ids.flat_map { |id| @reports.fetch(id, []).map(&:id) })
    end

    # The team page sends its changes here and gets the person back.
    def destination_for(team_id)
      back = params[:back].presence_in(%w[agents projects])
      back && team_id ? member_coworker_team_path(team_id, tab: back) : member_coworker_hierarchy_path(team_id:, view: reading_order)
    end

    def require_local_member
      response.headers["Cache-Control"] = "no-store"
      return head :not_found unless Rails.env.local? && !Coworkers.remote? && request.local? && %w[127.0.0.1 localhost [::1]].include?(request.host)
      head :not_found unless Current.account == Current.true_account && Connections::CoworkerMembership.internal(Current.organization).exists?(account_id: Current.account.id)
    end

    def require_manager = require_permission!("organization.manage")
    def reading_order = params[:view] == "list" ? "list" : "tree"

    def changes(command)
      if command == "create"
        { name: params[:name] } if params[:name].is_a?(String)
      elsif command.in?(%w[link unlink])
        { project_id: params[:project_id], share: command == "link" } if params[:project_id].is_a?(String)
      elsif command == "add_role"
        return unless params[:project_ids].is_a?(Array) && params[:project_ids].any?
        return unless params[:name].is_a?(String) && params[:instructions].is_a?(String)

        { name: params[:name], instructions: params[:instructions], project_ids: params[:project_ids] }
      else
        return unless params[:puck_id].is_a?(String)
        return if (command == "report_to" || params.key?(:supervisor_id)) && !params[:supervisor_id].is_a?(String)

        params.permit(:puck_id, :supervisor_id).to_h.symbolize_keys
      end
    end

    def error_message(code)
      key = case code
      when "R422-COWORKERS-006" then "cycle"
      when "R409-COWORKERS-006" then "conflict"
      when "R403-COWORKERS-003" then "scope"
      else "invalid"
      end
      t("member.coworker_hierarchy.errors.#{key}")
    end
  end
end
