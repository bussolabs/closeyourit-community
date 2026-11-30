# frozen_string_literal: true

module Member
  # CYRA-1223 — the morning summaries of the automatic round: newest first, what passed with no person, what stopped
  # and why, what waits for a decision. Read-only, the twin of the numbers page and behind the same permission; it
  # exists only for who decides on agent work, and shows them only the tickets they decide on.
  class AutomationSummariesController < Member::BaseController
    before_action :require_view
    before_action :require_decider

    def index
      days = ::Agents::DailySummaries::ForViewer.call(account: Current.account, organization: current_organization,
                                                      visible_projects: visible.projects, visible_tickets: visible.tickets)
      @pagination = Pagination.from_array(days, page: params[:page], per: requested_per(Pagination::DEFAULT_PER))
      @days = @pagination.records
    end

    private

    def require_view
      return if can_view_agents?

      require_permission!("agents.view")
    end

    def require_decider
      return if decider?

      redirect_to member_automation_numbers_path, alert: t("member.automation_summaries.index.not_decider")
    end

    # Who decides on agent work: the effective CTO of a project, or a reviewer where the project lets them decide.
    def decider?
      cto = ::Agents::Workflows::CtoProjects
      scope = { account: Current.account, organization: current_organization, visible_projects: visible.projects }
      cto.any?(**scope) || cto.decided_tickets(visible.tickets, **scope).exists?
    end
  end
end
