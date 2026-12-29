# frozen_string_literal: true

module Member
  module Tickets
    # CYRA-1474 — the panel alone, reloaded by the open page when the request moves.
    class IntakesController < Member::BaseController
      permission_not_required "Reading the check of a ticket the person already sees; the panel speaks to its author only."

      def show
        ticket = visible.tickets.find(params[:ticket_id])
        intake = ::Ticketing::Intake.new(ticket:, account: Current.account, organization: Current.organization)
        render partial: "member/tickets/intake", locals: { ticket:, intake: }
      end
    end
  end
end
