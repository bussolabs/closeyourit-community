# frozen_string_literal: true

module Member
  module Tickets
    module Review
      # Notes on lines of the delivered code, from the Changes tab (CYRA-1135). Same gate as the
      # rejection they travel with (tickets.edit): without it the request is refused on the server.
      # The tab is for the organization's own people only, and so are its notes.
      class NotesController < Member::BaseController
        before_action :set_ticket
        before_action :require_internal_member!
        before_action :require_edit_permission!
        before_action :set_note, only: %i[update destroy]

        def create
          result = ::Ticketing::SaveReviewNote.call(ticket: @ticket, author: Current.account, params: note_params)
          respond_with(result, notice: t("member.tickets.changes.notes.created"))
        end

        def update
          result = ::Ticketing::SaveReviewNote.call(ticket: @ticket, author: Current.account, params: note_params,
                                                    note: @note)
          respond_with(result, notice: t("member.tickets.changes.notes.updated"))
        end

        def destroy
          @note.destroy!
          redirect_to member_ticket_path(@ticket, tab: "changes"), notice: t("member.tickets.changes.notes.deleted")
        end

        private

        # Anti-BOLA: the ticket among the visible ones, the note among that ticket's notes (404 otherwise).
        def set_ticket
          @ticket = visible.tickets.find(params[:ticket_id])
        end

        def set_note
          @note = @ticket.review_notes.find(params[:id])
        end

        def require_internal_member!
          return if Connections::Membership.internal_actor?(account: Current.account, organization: Current.organization)

          head :not_found
        end

        def require_edit_permission!
          require_permission!("tickets.edit", scope: @ticket.project)
        end

        def note_params
          params.permit(:path, :start_line, :end_line, :body)
        end

        def respond_with(result, notice:)
          if result.ok?
            redirect_to member_ticket_path(@ticket, tab: "changes", anchor: "review-note-#{result.value.id}"), notice: notice
          else
            redirect_to member_ticket_path(@ticket, tab: "changes"), alert: result.error.message
          end
        end
      end
    end
  end
end
