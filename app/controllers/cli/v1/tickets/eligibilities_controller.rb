# frozen_string_literal: true

module Cli
  module V1
    module Tickets
      # A person says who may work the ticket (CYRA-184): "blocked" keeps it for people, "allowed" gives the go-ahead,
      # "auto" takes the mark away and the ticket is allowed again. Same service and same `tickets.edit` gate as the page.
      # Singleton come status/reviewer — e come lì, il campo NON è in ticket_params: si cambia solo
      # da qui. Anti-BOLA: ticket dentro @project (visible_projects) → fuori scope = R404.
      class EligibilitiesController < Cli::V1::BaseController
        before_action :set_project!
        before_action :set_ticket

        DECISIONS = { "allowed" => :human, "blocked" => :human, "auto" => :reset }.freeze

        def update
          return unless require_permission!("tickets.edit", scope: @project)

          decision = params[:eligibility].to_s
          source = DECISIONS[decision]
          return invalid_decision if source.nil?

          result = Ticketing::SetAgentEligibility.call(
            ticket: @ticket, source: source,
            eligibility: (decision unless source == :reset),
            reason: params[:reason].presence,
            actor: Current.account, true_actor: Current.account
          )
          if result.err?
            return render_error(result.error.code, result.error.message,
                                status: result.error.status, details: result.error.details)
          end

          render_ok(TicketSerializer.new(@ticket.reload))
        end

        private

        def invalid_decision
          render_error("R422-TICKET-014", "eligibility must be allowed, blocked or auto",
                       status: :unprocessable_content)
        end

        def set_ticket
          @ticket = find_ticket!(@project, params[:ticket_id])
        end
      end
    end
  end
end
