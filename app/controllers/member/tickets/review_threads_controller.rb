# frozen_string_literal: true

module Member
  module Tickets
    # CYRA-1136 — the open GitHub review threads of the ticket's pull request, loaded after the page in a
    # lazy frame: GitHub can be slow or down, and the ticket page must not wait for it nor break.
    class ReviewThreadsController < Member::BaseController
      permission_not_required "Reads the threads of a ticket the reader already sees.", only: :index

      def index
        return head :not_found unless Connections::Membership.internal_actor?(account: Current.account, organization: Current.organization)

        ticket = visible.tickets.find(params[:ticket_id])

        render partial: "member/tickets/review_threads/panel", layout: false,
               locals: { reading: ::Ticketing::Github::ReviewThreads.call(ticket:) }
      end
    end
  end
end
