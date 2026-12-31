# frozen_string_literal: true

module Member
  class CoworkerKnowledgeController < BaseController
    include CoworkerScoped
    permission_not_required "Knowledge operations check the current membership, project and reviewer permission"
    before_action :require_local_member

    def show
      browse("")
    end

    def search
      browse(params[:query])
    end

    def create
      input = params[:input]
      return head :unprocessable_content unless input.is_a?(ActionController::Parameters)

      result = Coworkers::Knowledge::Suggest.call(**context, token: params[:token], title: input[:title],
                                                 body: input[:body], source: input[:source],
                                                 previous_id: params[:previous_id], expected_version: params[:expected_version])
      finish(result, view: "pending")
    end

    def decide
      result = Coworkers::Knowledge::Decide.call(**context, token: params[:token], id: params[:id],
                                                 command: params[:command], confirmed: params[:confirm] == "1",
                                                 version: params[:version])
      finish(result, view: "current")
    end

    # The note stops being used and is never learned again.
    def forget
      page = Coworkers::Knowledge::Forget.call(**context, id: params[:id])
      return head page.error.status if page.err?

      redirect_to member_coworker_knowledge_path(**context.slice(:team_id, :project_id).compact, view: "own"),
                  notice: t("member.coworker_knowledge.forgotten"), status: :see_other
    end

    private

    def require_local_member
      response.headers["Cache-Control"] = "no-store"
      # The search is a plain form: with "no-referrer" browsers send a null origin and Rails refuses it.
      response.headers["Referrer-Policy"] = "same-origin"
      return head :not_found unless Rails.env.local? && !Coworkers.remote? && request.local? && %w[127.0.0.1 localhost [::1]].include?(request.host)
      head :not_found unless Current.account == Current.true_account
    end

    def context
      { account: Current.account, organization: Current.organization, team_id: params[:team_id], project_id: params[:project_id] }
    end

    def browse(query)
      result = Coworkers::Knowledge::Browse.call(**context, view: params[:view], page: params.fetch(:page, 1), query:)
      return head result.error.status if result.err?

      @puckies = visible.coworker_puckies.order(:name).to_a
      @page = result.value
      @query = query
      @location = { team_id: @page.team_id, project_id: @page.project_id }.compact
      render :show
    end

    def finish(result, view:)
      if result.err?
        return head :not_found if result.error.status == :not_found

        flash[:alert] = t("member.coworker_knowledge.invalid")
      else
        flash[:notice] = t("member.coworker_knowledge.saved.#{result.value.status}")
      end
      redirect_to member_coworker_knowledge_path(**context.slice(:team_id, :project_id).compact, view:), status: :see_other
    end
  end
end
