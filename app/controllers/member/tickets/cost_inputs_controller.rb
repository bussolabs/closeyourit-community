# frozen_string_literal: true

module Member
  module Tickets
    class CostInputsController < Member::BaseController
      before_action :set_ticket
      before_action -> { require_permission!("tickets.edit", scope: @ticket.project) }

      def update
        return head :forbidden unless can_view_agents?

        workflow = @ticket.agent_workflow
        return head :not_found unless workflow

        inputs = params.require(:rates)
        return head :bad_request unless inputs.is_a?(ActionController::Parameters)

        values = ::Agents::Attempts::TicketCosts::KEYS.index_with { |key| inputs[key] }.compact_blank
        return head :unprocessable_content unless values.values.all? { |v| v.is_a?(String) && v.match?(/\A\d{1,8}(?:\.\d{1,6})?\z/) }

        workflow.update!(cost_inputs: values)
        redirect_to member_ticket_path(@ticket, tab: "automation"), status: :see_other
      end

      private

      def set_ticket
        @ticket = visible.tickets.find(params[:ticket_id])
      end
    end
  end
end
