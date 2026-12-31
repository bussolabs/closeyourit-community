# frozen_string_literal: true

module Member
  class CoworkerPlansController < BaseController
    include CoworkerScoped
    permission_not_required "Local plans verify ownership, current membership and ticket permissions on each decision"
    before_action :require_local_operator

    def index
      @page = params[:page].to_s.to_i.clamp(1, 100_000)
      @puckies = visible.coworker_puckies.order(:name).to_a
      @device_id = Coworkers::Device.macs.live.where(account: Current.account, organization: Current.organization).pick(:id)
      return head :not_found if !@device_id && (params.key?(:delegation_id) || params.key?(:event_id))
      return unless @device_id
      return show_brief if params.key?(:delegation_id)
      load_route if params.key?(:event_id)

      result = Coworkers::Plans::List.call(**operator(@device_id), page: @page)
      return head :not_found if result.err?

      @groups = result.value[:plans].group_by { |plan| [ plan["group_id"], plan["status"] ] }
      @more = result.value[:more]
      @runs = Coworkers::Run.where(account: Current.account, puck_id: @puckies.reject(&:team?).map(&:id),
                                   kind: "chat", channel: %w[web app], status: "completed", parent_run_id: nil,
                                   proposal_superseded: false, stop_requested: false)
                            .preload(:puck).order(created_at: :desc, id: :desc).limit(100).to_a
    end

    def create
      body = request.request_parameters
      key = body["ticket_code"]
      writes = body.fetch("writes_value", "")
      folder = body.fetch("folder_value", "")
      return invalid unless key.is_a?(String) && key.bytesize <= 100 && writes.is_a?(String) && writes.bytesize <= 2420 &&
                            folder.is_a?(String) && !key.include?("\0")

      id = visible.tickets.joins(:project).where("concat(projects.key, '-', ticketing_tickets.number) = ?", key.strip.upcase).pick(:id)
      handoff = body.slice("event_id", "specialist_id").to_h.symbolize_keys
      result = Coworkers::Plans::Prepare.call(**operator(body["device_id"]), run_id: body["run_id"], ticket_id: id, **handoff,
                                               check: body["check"], folder: folder.empty? ? nil : folder, writes: writes.lines(chomp: true))
      respond(result, "prepared")
    end

    def decide
      body = request.request_parameters
      selected, versions = body.values_at("selected", "versions")
      return invalid unless selected.is_a?(Array) && selected.size.between?(1, Coworkers::Plans::Operation::SIZE) && versions.is_a?(Hash)

      plans = selected.map do |id|
        row = versions[id]
        return invalid unless row.is_a?(Hash) && row.keys.sort == %w[digest version] && /\A[1-9]\d{0,9}\z/.match?(row["version"].to_s)

        row.merge("id" => id, "version" => row.fetch("version").to_i)
      end
      result = Coworkers::Plans::Decide.call(**operator(body["device_id"]), plans:, decision: body["decision"], source: "web")
      respond(result, body["decision"])
    end

    private

    def operator(id) = { account: Current.account, organization: Current.organization, device_id: id }

    def load_route
      @route = Coworkers::Delegations::Mandate.new(**operator(@device_id), event_id: params[:event_id])
      @ticket = visible.tickets.preload(:project).find(@route.ticket_id)
      raise ActiveRecord::RecordNotFound if Coworkers::Delegation.exists?(room_event_id: @route.event.id)
    end

    def show_brief
      result = Coworkers::Scope.knowledge_for_delegation(account: Current.account, organization: Current.organization,
                                                         delegation_id: params[:delegation_id])
      return head :not_found if result.err?

      @brief = result.value
      render :brief
    end

    def invalid
      redirect_to member_coworker_plans_path, status: :see_other, alert: t("member.coworker_plans.invalid")
    end

    def respond(result, message)
      return head :not_found if result.err? && result.error.status == :not_found
      return invalid if result.err? && result.error.status == :unprocessable_content

      if result.ok?
        redirect_to member_coworker_plans_path, status: :see_other, notice: t("member.coworker_plans.done.#{message}")
      else
        redirect_to member_coworker_plans_path, status: :see_other, alert: t("member.coworker_plans.stale")
      end
    end

    def require_local_operator
      response.headers["Cache-Control"] = "no-store"
      response.headers["Referrer-Policy"] = "no-referrer"
      return head :not_found unless Rails.env.local? && request.local? && !Coworkers.remote? && %w[127.0.0.1 localhost [::1]].include?(request.host)
      return if Current.account == Current.true_account && Connections::CoworkerMembership.internal(Current.organization).exists?(account_id: Current.account.id)

      head :not_found
    end
  end
end
