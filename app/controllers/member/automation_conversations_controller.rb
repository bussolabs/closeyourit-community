# frozen_string_literal: true

module Member
  # CYRA-1140 — search the saved conversations of past attempts for a text, an error code or a file path.
  # Same gate as the other automation pages, and only for the organization's own people: a customer never
  # reads a machine's conversation, as on the ticket (CYAU-283). Results come only from visible projects.
  class AutomationConversationsController < Member::BaseController
    before_action :require_view
    before_action :require_internal

    def index
      hits = search_q.present? ? search : []
      @pagination = Pagination.from_array(hits, page: params[:page], per: requested_per(Pagination::DEFAULT_PER))
      @hits = @pagination.records
    end

    private

    def search
      ::Agents::Conversations::Search.call(query: search_q, organization: current_organization, tickets: visible.tickets)
    end

    def require_view
      return if can_view_agents?

      require_permission!("agents.view")
    end

    def require_internal
      return if ::Connections::Membership.internal_actor?(account: Current.account, organization: current_organization)

      redirect_to member_home_path, alert: t("member.automation_conversations.index.not_internal")
    end
  end
end
