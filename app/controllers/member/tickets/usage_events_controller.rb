# frozen_string_literal: true

module Member
  module Tickets
    class UsageEventsController < Member::BaseController
      before_action :set_ticket
      before_action -> { require_permission!("tickets.edit", scope: @ticket.project) }

      def update
        return head :forbidden unless can_view_agents?

        project = visible.projects.analytics_collecting.find(@ticket.project_id)
        definition = project.analytics_event_definitions.find(params[:event_id]) if params[:event_id].present?
        workflow = @ticket.agent_workflow
        return head :not_found unless workflow

        workflow.update!(usage_event_id: definition&.id)
        redirect_to member_ticket_path(@ticket, tab: "automation"), status: :see_other
      end

      private

      def set_ticket
        @ticket = visible.tickets.find(params[:ticket_id])
      end
    end
  end
end
