# frozen_string_literal: true

module Cli
  module V1
    module Assistant
      class ProposalsController < Cli::V1::BaseController
        def confirm
          with_proposal do |proposal, project|
            unless proposal.status_confirmed?
              result = ::Assistant::Proposals::Confirm.call(
                proposal: proposal, account: Current.account, organization: Current.organization,
                true_actor: Current.account, allowed_project_ids: [ project.id ]
              )
              next render_error(result.error.code, result.error.message, status: result.error.status) if result.err?
            end
            render_card(proposal.reload, project)
          end
        end

        def discard
          with_proposal do |proposal, project|
            unless proposal.confirmable? || proposal.status_discarded?
              next render_error("R409-PROPOSAL-001", I18n.t("member.assistant.proposals.errors.not_confirmable"), status: :conflict)
            end
            proposal.update!(status: :discarded) unless proposal.status_discarded?
            render_card(proposal, project)
          end
        end

        private

        def with_proposal
          conversations = ::Assistant::Conversation.for(account: Current.account, organization: Current.organization, kind: :tools)
          replies = ::Assistant::Message.where(conversation: conversations, role: :assistant, status: :complete)
          scope = ::Assistant::Proposal.where(message: replies, account: Current.account,
                                              organization: Current.organization, kind: :create_ticket)
          ::Assistant::Proposal.transaction do
            proposal = scope.lock.find(params[:id])
            project = visible_projects.find(proposal.payload["project_id"])
            yield proposal, project
          end
        end

        def render_card(proposal, project)
          ticket = project.tickets.find_by(id: proposal.result_id) if proposal.status_confirmed?
          codes = ticket ? { ticket.id => ticket.code } : {}
          render_ok(AssistantTicketProposalSerializer.new(proposal, params: { codes: codes }))
        end
      end
    end
  end
end
