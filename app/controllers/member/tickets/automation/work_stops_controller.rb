# frozen_string_literal: true

module Member
  module Tickets
    module Automation
      # CYRA-1134 — «Ferma» the work a machine holds on the ticket: the ticket goes free at the machine's
      # next renewal and the work waits for a person to retry it. Behind agents.manage, confirmed on click.
      class WorkStopsController < BaseController
        before_action -> { require_permission!("agents.manage") }

        def create
          ticket = visible.tickets.find(params[:ticket_id])
          result = ::Agents::Leases::RequestStop.call(ticket:, actor: Current.account)
          redirect_to_automation(ticket, result, "member.tickets.automation.steering.stopped_notice")
        end
      end
    end
  end
end
