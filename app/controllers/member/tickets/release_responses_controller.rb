# frozen_string_literal: true

module Member
  module Tickets
    class ReleaseResponsesController < Member::BaseController
      permission_not_required "Only the reporter of a visible ticket may respond to its current deployment."

      def create
        ticket = visible.tickets.find(params[:ticket_id])
        ticket.with_lock do
          at = Ticketing::ReleaseResponse.available_at(ticket, Current.account)
          return head :not_found unless at && params[:release] == at.iso8601(6)
          return head :unprocessable_content unless Ticketing::ReleaseResponse::ANSWERS.include?(params[:answer])

          Ticketing::ReleaseResponse.find_or_create_by!(ticket:, account: Current.account, released_at: at) do |row|
            row.answer = params[:answer]
          end
        end
        redirect_to member_ticket_path(ticket), notice: t("release_outcomes.received"), status: :see_other
      end
    end
  end
end
