# frozen_string_literal: true

module Member
  module Tickets
    module Automation
      # CYRA-1136 — Send the GitHub review threads ticked in the ticket's GitHub panel. Same
      # gate as rejecting the review (tickets.edit), because it is a rejection with the comments attached.
      class ReviewCommentsController < BaseController
        before_action :set_ticket
        before_action -> { require_permission!("tickets.edit", scope: @ticket.project) }

        def create
          return head :not_found unless Connections::Membership.internal_actor?(account: Current.account, organization: Current.organization)

          result = ::Ticketing::SendReviewComments.call(
            organization: Current.organization, ticket: @ticket, thread_ids: params[:thread_ids],
            actor: Current.account, true_actor: Current.true_account
          )
          redirect_to_automation(@ticket, result, "member.tickets.github.review_threads.sent")
        end

        private

        def set_ticket
          @ticket = visible.tickets.find(params[:ticket_id])
        end
      end
    end
  end
end
