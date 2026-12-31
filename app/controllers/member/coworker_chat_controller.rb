# frozen_string_literal: true

module Member
  class CoworkerChatController < BaseController
    include CoworkerScoped
    permission_not_required "Every local operation checks the current human, organization and room membership"
    before_action :require_local_session

    def show
      display
    end

    def create
      return head :not_found if params.key?(:puck_author_id) || params.key?(:author_id)
      return display if params[:read] == "1"

      result = Coworkers::Rooms::Post.call(**context, body: params[:input], token: params[:token], ticket_token: params[:ticket_token],
                                           files: params[:input_files], count: params[:input_count], mention: request.request_parameters["mention_token"],
                                           action: request.request_parameters["probe"])
      if request.format.json?
        return render json: { posted: true } if result.ok?
        return head :unprocessable_content if result.error.code.start_with?("R422")

        return head :not_found
      end
      return back_to_room if result.ok?
      return render(:expired, layout: false, status: :not_found) unless result.error.code == "R422-COWORKERS-021"

      @invalid = true
      display
    end

    def favorite
      selected = { "1" => true, "0" => false }[params[:selected]]
      result = Coworkers::Rooms::Favorite.call(**context, selected:, token: params[:token])
      result.ok? ? back_to_room : head(:not_found)
    end

    def undo
      result = Coworkers::Teams::Undo.call(account: Current.account, organization: Current.organization, change_id: params[:change_id])
      return head :not_found if result.err? && result.error.status == :not_found

      message = result.ok? ? { notice: t("member.coworker_chat.director_turn.undone") } : { alert: t("member.coworker_chat.director_turn.too_late") }
      redirect_to member_coworker_chat_path(channel: "director"), status: :see_other, **message
    end

    def goal
      decision = params[:decision].presence_in(%w[approve decline])
      return head :unprocessable_content unless decision

      result = Coworkers::Goals::Decide.call(account: Current.account, organization: Current.organization, goal_id: params[:goal_id],
                                             approve: decision == "approve")
      message = result.ok? ? { notice: t("member.coworker_goals.saved.#{result.value.status}") } : { alert: t("member.coworker_goals.unavailable") }
      redirect_to after_decision, status: :see_other, **message
    end

    def task
      result = Coworkers::Goals::Answer.call(account: Current.account, organization: Current.organization, task_id: params[:task_id],
                                             decision: params[:decision], note: params[:note])
      message = result.ok? ? { notice: t("member.coworker_goals.answered") } : { alert: t("member.coworker_goals.task_unavailable") }
      redirect_to after_decision, status: :see_other, **message
    end

    def tickets
      result = Coworkers::Rooms::Tickets.call(**context, token: params[:token], query: request.request_parameters["query"])
      return head :not_found if result.err?

      render json: { tickets: result.value }
    end

    def download
      result = Coworkers::Rooms::Download.call(**context, file_id: params[:file_id])
      return head :not_found if result.err?

      response.headers["Content-Security-Policy"] = "default-src 'none'; sandbox"
      response.headers["X-Content-Type-Options"] = "nosniff"
      send_data result.value.payload, type: "application/octet-stream", filename: result.value.filename, disposition: "attachment"
    end

    private

    def display
      query = request.request_parameters["query"] if request.post?
      refresh = !@invalid && params[:refresh] == "1"
      result = Coworkers::Rooms::History.call(**context, query:, before: params[:before], previews: !refresh)
      return head :not_found if result.err?

      @page = result.value
      @entry = @page.entry
      @coworker_chat_directory = @page.directory
      return render partial: "history" if refresh

      @puckies = @coworker_chat_directory.puckies
      @previews = @page.previews
      @draft_owner = Digest::SHA256.hexdigest([ Current.session.id, Current.account.id, Current.organization.id, @coworker_chat_directory.revision ].join("/"))
      render :show, status: @invalid ? :unprocessable_content : :ok
    end

    def context
      { account: Current.account, organization: Current.organization,
        channel: params.fetch(:channel, request.get? || request.head? ? "director" : nil) }
    end

    def after_decision
      params[:back] == "approvals" ? member_coworker_approvals_path : member_coworker_chat_path(channel: "director")
    end

    def back_to_room
      redirect_to member_coworker_chat_path(channel: params[:channel]), status: :see_other
    end

    def require_local_session
      response.headers["Cache-Control"] = "no-store"
      # Nothing leaves this site. With "no-referrer" browsers send a null origin and Rails refuses the plain forms.
      response.headers["Referrer-Policy"] = "same-origin"
      return if Rails.env.local? && request.local? && %w[127.0.0.1 localhost [::1]].include?(request.host) &&
                Current.account == Current.true_account && !Coworkers.remote?

      head :not_found
    end
  end
end
