# frozen_string_literal: true

module Member
  class ActionSourcesController < Member::BaseController
    permission_not_required "Personal inbox, scoped to the signed-in human membership. Sharing requires a visible project."
    before_action :require_personal_vault_owner
    before_action :load_membership
    rescue_from ::Intake::Transport::Error, with: :unavailable

    def index
      @sources = sources.index_by(&:provider)
      @projects = visible.projects.order(:name).pluck(:name, :id)
    end

    def create
      return head :bad_request unless PersonalActionSource::PROVIDERS.include?(params[:provider])

      flow, url = ::Intake::Oauth.new(params[:provider]).start(callback_member_action_sources_url, @membership)
      session[:intake_flow] = flow
      redirect_to url, allow_other_host: true, status: :see_other
    rescue KeyError
      unavailable
    end

    def callback
      flow = session.delete(:intake_flow)
      return head :forbidden unless flow && flow["membership"] == @membership.id && flow["expires"] > Time.current.to_i &&
        ActiveSupport::SecurityUtils.secure_compare(flow.fetch("state"), params[:state].to_s) && params[:code].is_a?(String)

      provider = flow.fetch("provider")
      data = ::Intake::Oauth.new(provider).finish(flow, params[:code])
      source = sources.find_or_initialize_by(provider:)
      source.update!(authorization: data.to_json, previews: nil, synced_at: nil, failed: false)
      ::Intake::SyncJob.perform_later(source.id)
      redirect_to member_action_sources_path, status: :see_other
    rescue KeyError
      unavailable
    end

    def update
      source = sources.find(params[:id])
      source.with_lock do
        items = source.items
        title = items[params[:item].to_s]
        return head :not_found unless title.present?

        unless params[:dismiss] == "1"
          project = visible.projects.find(params[:project_id])
          result = ::Ideas::CreateIdea.call(organization: Current.organization, author: Current.account,
            params: { project_id: project.id, title:, problem: title })
          return head :unprocessable_content if result.err?
        end
        items[params[:item]] = nil
        source.update!(previews: items.to_json)
      end
      redirect_to member_action_sources_path, status: :see_other
    end

    def destroy
      sources.find(params[:id]).destroy!
      redirect_to member_action_sources_path, status: :see_other
    end

    private

    def load_membership
      @membership = Current.organization.memberships.find_by!(account: Current.account)
      head :forbidden unless Current.account.human?
    end

    def sources = PersonalActionSource.where(membership: @membership)

    def unavailable
      redirect_to member_action_sources_path, alert: t("action_sources.unavailable"), status: :see_other
    end
  end
end
