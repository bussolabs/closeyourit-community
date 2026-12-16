# frozen_string_literal: true

module Member
  module Tickets
    class LaunchDraftsController < Member::BaseController
      before_action :set_ticket
      before_action -> { require_permission!("tickets.edit", scope: @ticket.project) }

      def create
        submit(mode: "create")
      end

      def update
        modes = params[:confirm] == "1" ? %w[save confirm refresh] : %w[save confirm]
        submit(mode: params[:mode].presence_in(modes), revision: params[:revision], prompt: params[:prompt])
      end

      private

      def set_ticket
        @ticket = visible.tickets.find(params[:ticket_id])
      end

      def submit(**options)
        outcome = ::Agents::Workflows::LaunchDraft.call(ticket: @ticket, actor: Current.account, true_actor: Current.true_account, **options)
        key = %i[saved confirmed].include?(outcome) ? :notice : :alert
        redirect_to member_ticket_path(@ticket, anchor: "launch-draft"), status: :see_other,
                    flash: { key => t("member.tickets.launch_draft.#{outcome}") }
      end
    end
  end
end
