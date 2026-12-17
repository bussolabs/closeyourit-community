# frozen_string_literal: true

module Cli
  module V1
    module Agents
      # `cyi agents sessions search` (CYRA-1140): the past attempts whose saved conversation names a text, an
      # error code or a file path. Same search and gates as /member/automation/conversations: agents.view, the
      # organization's own people only, tickets of the visible projects only.
      class ConversationsController < Cli::V1::BaseController
        include SkillReleaseAccess

        before_action :require_view
        before_action :require_internal

        def index
          hits = ::Agents::Conversations::Search.call(query: params[:q], organization: Current.organization,
                                                      tickets: visible_tickets)
          render_ok(hits.map { |hit| serialize(hit) })
        end

        # CYCL-83 — one saved conversation (by attempt id) with the ticket branch, for `cyi agents attempts resume`.
        # Same gates as the search; a conversation past retention or of a hidden ticket is simply not found.
        def show
          conversation = ::Agents::AttemptConversation.visible
            .joins(attempt: :workflow)
            .where(agents_attempts: { organization_id: Current.organization.id })
            .where(agents_workflows: { ticket_id: visible_tickets.select(:id) })
            .find_by(attempt_id: params[:id])
          return render_error("R404-CONV-001", "Conversation not found", status: :not_found) unless conversation

          attempt = conversation.attempt
          ticket = attempt.workflow.ticket
          render_ok({ attempt_id: attempt.id, ticket: ticket.code, ticket_title: ticket.title,
                      branch: "ticket/#{ticket.code}", runtime: attempt.runtime, started_at: attempt.started_at,
                      truncated: conversation.truncated, messages: conversation.messages })
        end

        private

        def require_internal
          return true if ::Connections::Membership.internal_actor?(account: Current.account, organization: Current.organization)

          render_error("R403-CLIAUTH-002", "Permission denied", status: :forbidden)
          false
        end

        def serialize(hit)
          attempt = hit.attempt
          { attempt_id: attempt.id, phase: attempt.phase, status: attempt.status,
            started_at: attempt.started_at, ticket: hit.ticket.code, ticket_title: hit.ticket.title,
            role: hit.role, message_index: hit.message_index, snippet: hit.snippet,
            path: Rails.application.routes.url_helpers.member_ticket_path(
              hit.ticket, tab: "automation", conversation: attempt.id, anchor: "conversation-message-#{hit.message_index}"
            ) }
        end
      end
    end
  end
end
