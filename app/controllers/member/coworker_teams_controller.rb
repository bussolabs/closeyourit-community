# frozen_string_literal: true

module Member
  # The pages of one local team, as in the Mac app (CYRA-1510). Changes go through the hierarchy endpoint.
  class CoworkerTeamsController < BaseController
    include CoworkerScoped
    permission_not_required "The chart checks active team membership and visible projects (CYRA-1510)"
    before_action :require_local_viewer
    TABS = %w[agents projects work].freeze
    SORT_COLUMNS = {
      "code" => :number, "title" => "LOWER(ticketing_tickets.title)",
      "status" => { expr: "types_ticket_statuses.position", joins: :status }, "updated" => :updated_at
    }.freeze

    def show
      result = Coworkers::Teams::Chart.call(account: Current.account, organization: Current.organization, team_id: params[:id])
      return head :not_found if result.err?

      @chart = result.value
      @tab = @back = params[:tab].presence_in(TABS) || "agents"
      send(:"load_#{@tab}")
    end

    private

    def load_agents
      @rows = @chart.roles
      entries = helpers.local_coworker_entries.select { |entry| entry.team_id == @chart.team_id }
      @people = Coworkers::Office::Crew.new(entries:, account: Current.account, organization: Current.organization).people.index_by(&:id)
    end

    def load_projects
      @projects = team_projects.order(:name).to_a
      live = team_tickets.merge(Types::TicketStatus.where.not(category: :done)).group(:project_id)
      @counts = { open: live, progress: live.merge(Types::TicketStatus.category_in_progress.where(review_gate: false)),
                  review: live.merge(Types::TicketStatus.review_gates) }.transform_values(&:count)
      @available = @chart.can_manage ? visible.projects.where.not(id: @chart.projects.keys).order(:name).pluck(:name, :key, :id) : []
    end

    def load_work
      @category = params[:category].presence_in(Types::TicketStatus.categories.keys)
      scope = @category ? team_tickets.where(types_ticket_statuses: { category: @category }) : team_tickets
      found = Ticketing::LinkableTickets.call(scope: scope.preload(:status), query: search_q, all: true, limit: nil)
      # Open work first, then the latest closed one.
      found = found.reorder(Arel.sql("types_ticket_statuses.category = 2"), updated_at: :desc, id: :asc)
      @pagination = paginate(sorted(found, columns: SORT_COLUMNS))
      @any = @pagination.records.any? || team_tickets.exists?
    end

    def team_projects = visible.projects.where(id: @chart.projects.keys)
    def team_tickets = visible.tickets.joins(:status).where(project_id: @chart.projects.keys)
  end
end
