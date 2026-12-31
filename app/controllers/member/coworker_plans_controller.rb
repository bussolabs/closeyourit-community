# frozen_string_literal: true

module Member
  # What the Mac may read for a handoff it already took. The director and the leads decide the work of the teams, so
  # nothing is prepared or authorized here anymore (CYRA-1510).
  class CoworkerPlansController < BaseController
    include CoworkerScoped
    permission_not_required "The knowledge service checks current membership, project and handoff on each read"
    before_action :require_local_viewer

    def index
      response.headers["Referrer-Policy"] = "no-referrer"
      result = Coworkers::Scope.knowledge_for_delegation(account: Current.account, organization: Current.organization,
                                                         delegation_id: params[:delegation_id])
      return head :not_found if result.err?

      @puckies = visible.coworker_puckies.order(:name).to_a
      @brief = result.value
      render :brief
    end
  end
end
