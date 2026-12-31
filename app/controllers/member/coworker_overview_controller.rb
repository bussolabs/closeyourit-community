# frozen_string_literal: true

module Member
  # Why the Puckies' work moves or waits (CYRA-1494). Goals belong to who approved them, so each person reads only their own.
  class CoworkerOverviewController < BaseController
    include CoworkerScoped
    include Listable
    permission_not_required "Shows only the viewer's own goals on projects they can open (CYRA-1494)"
    before_action :require_local_viewer

    SORT_COLUMNS = {
      "task" => ->(row) { row.task.title.downcase }, "state" => ->(row) { Coworkers::Goals::Overview::STATES.index(row.state) },
      "team" => ->(row) { row.task.team.name.downcase }, "since" => ->(row) { row.since }
    }.freeze

    def show
      @puckies = visible.coworker_puckies.order(:name).to_a
      @teams = Coworkers::Team.where(organization: Current.organization).order(:name).pluck(:name, :id)
      @team_id = params[:team_id].presence_in(@teams.map(&:last))
      @overview = Coworkers::Goals::Overview.new(account: Current.account, organization: Current.organization, projects: visible.projects,
                                                 days: params[:days].to_i, team_id: @team_id)
      @state = params[:state].presence_in(Coworkers::Goals::Overview::STATES)
      rows = @overview.rows.select { |row| (@state.nil? || row.state == @state) && matches?(row) }
      @pagination = Pagination.from_array(sorted_rows(rows, columns: SORT_COLUMNS), page: params[:page], per: requested_per(Pagination::DEFAULT_PER))
    end

    private

    def matches?(row)
      search_q.blank? || [ row.task.title, row.task.ticket&.code, row.task.puck&.name ].compact.any? { |text| text.downcase.include?(search_q.downcase) }
    end
  end
end
