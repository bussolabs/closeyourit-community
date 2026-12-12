# frozen_string_literal: true

module Member
  module Tickets
    module Automation
      # CYRA-1134 — «Pausa» (POST) and «Riprendi» (DELETE) on the work a machine holds on the ticket.
      # Behind agents.manage, a dangerous key: the buttons carry the confirmation.
      class WorkPausesController < BaseController
        before_action -> { require_permission!("agents.manage") }

        def create
          ticket = visible.tickets.find(params[:ticket_id])
          result = ::Agents::Leases::RequestPause.call(ticket:, actor: Current.account)
          redirect_to_automation(ticket, result, "member.tickets.automation.steering.paused_notice")
        end

        def destroy
          ticket = visible.tickets.find(params[:ticket_id])
          result = ::Agents::Leases::RequestResume.call(ticket:, actor: Current.account)
          redirect_to_automation(ticket, result, "member.tickets.automation.steering.resumed_notice")
        end
      end
    end
  end
end
