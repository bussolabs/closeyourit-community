# frozen_string_literal: true

module Member
  module Tickets
    # CYRA-184 — the "only people" switch: a person keeps a ticket for people, or lets agents take it. It is
    # a safety choice, so it stays out of ticket_params and of the edit form. Same service as the CLI.
    class EligibilitiesController < Member::BaseController
      before_action :set_ticket
      before_action -> { require_permission!("tickets.edit", scope: @ticket.project) }

      CHOICES = %w[allowed blocked].freeze

      def update
        choice = params[:eligibility].to_s
        return redirect_back_with_alert(t("member.tickets.agent_eligibility.errors.invalid")) if CHOICES.exclude?(choice)

        result = Ticketing::SetAgentEligibility.call(
          ticket: @ticket, source: :human, eligibility: choice,
          reason: (params[:reason].to_s.strip.presence if choice == "blocked"),
          actor: Current.account, true_actor: Current.true_account
        )
        return redirect_back_with_alert(result.error.message) if result.err?

        redirect_back fallback_location: member_ticket_path(@ticket),
                      notice: t("member.tickets.agent_eligibility.updated.#{choice}")
      end

      private

      def redirect_back_with_alert(message)
        redirect_back fallback_location: member_ticket_path(@ticket), alert: message
      end

      # Anti-BOLA + scoping: ticket non visibile (o di altra org) → RecordNotFound (404).
      def set_ticket
        @ticket = visible.tickets.find(params[:ticket_id])
      end
    end
  end
end
