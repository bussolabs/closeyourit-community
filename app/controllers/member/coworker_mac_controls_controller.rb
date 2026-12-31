# frozen_string_literal: true

module Member
  class CoworkerMacControlsController < BaseController
    include CoworkerScoped
    permission_not_required "Local Mac checks are scoped to the requester and current project grants"
    before_action :require_local_requester

    def index
      @page = params[:page].to_s.to_i.clamp(1, 100_000)
      result = Coworkers::Assignments::MacControls.call(account: Current.account, organization: Current.organization, page: @page)
      return head :not_found if result.err?

      @checks = result.value
      @puckies = visible.coworker_puckies.order(:name).to_a
    end

    def update
      return head :unprocessable_content unless params[:confirm] == "1" && params[:version].is_a?(String)
      return head :unprocessable_content if params.key?(:attempt_id) && !params[:attempt_id].is_a?(String)

      result = Coworkers::Assignments::RequestStop.call(account: Current.account, organization: Current.organization,
                                                        assignment_id: request.path_parameters.fetch(:id),
                                                        version: params[:version], attempt_id: params[:attempt_id].presence)
      return head :not_found if result.err? && result.error.status == :not_found

      page = params[:page].to_s.to_i.clamp(1, 100_000)
      redirect_to member_coworker_mac_controls_path(page: page > 1 ? page : nil), status: :see_other,
                  alert: (t("member.coworker_mac_controls.conflict") if result.err?),
                  notice: (t("member.coworker_mac_controls.states.cancelled") if result.ok? && result.value.status == "cancelled")
    end

    private

    def require_local_requester
      response.headers["Cache-Control"] = "no-store"
      response.headers["Referrer-Policy"] = "no-referrer"
      return head :not_found unless Rails.env.local? && request.local? && !Coworkers.remote? && %w[127.0.0.1 localhost [::1]].include?(request.host)
      return if Current.account == Current.true_account && Connections::CoworkerMembership.internal(Current.organization).exists?(account_id: Current.account.id)

      head :not_found
    end
  end
end
