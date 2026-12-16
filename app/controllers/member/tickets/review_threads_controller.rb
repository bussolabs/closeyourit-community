# frozen_string_literal: true

module Member
  module Tickets
    # CYRA-1136 — the open GitHub review threads of the ticket's pull request, loaded after the page in a
    # lazy frame: GitHub can be slow or down, and the ticket page must not wait for it nor break.
    class ReviewThreadsController < Member::BaseController
      permission_not_required "Reads the threads of a ticket the reader already sees; sending them is gated " \
                              "by tickets.edit in Automation::ReviewCommentsController.", only: :index

      def index
        return head :not_found unless Connections::Membership.internal_actor?(account: Current.account, organization: Current.organization)

        @ticket = visible.tickets.find(params[:ticket_id])
        @reading = ::Ticketing::Github::ReviewThreads.call(ticket: @ticket)
        workflow = @ticket.agent_workflow
        # The button follows the rejection's gate: who cannot reject the review sees the threads only.
        @can_send = workflow&.review_comments_sendable? && @ticket.status.review_gate? &&
                    can?("tickets.edit", scope: @ticket.project)
        @sent_thread_ids = workflow ? workflow.review_comments.pending.pluck(:thread_id).to_set : Set.new

        render partial: "member/tickets/review_threads/panel", layout: false
      end
    end
  end
end
