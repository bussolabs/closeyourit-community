# frozen_string_literal: true

module Agents
  module Workflows
    class Cancel < ApplicationService
      include ConcludedTicketGate

      # CYRA-1327 — `by_server:` is the close the server decides when the attempts run out a second
      # time (Agents::Workflows::ExhaustedBudget): no manager behind it, so `cancelled_by` stays empty.
      def initialize(workflow:, actor:, reason:, by_server: false)
        @workflow = workflow
        @actor = actor
        @reason = reason.to_s.strip
        @by_server = by_server
      end

      def call
        return forbidden unless @by_server || authorized?
        return invalid if @reason.blank?
        return concluded_ticket if concluded_ticket?

        ApplicationRecord.transaction do
          @workflow.ticket.lock!
          @workflow.lock!
          # Solo il lease di un host: annullare l'automazione ferma gli agenti, non toglie il ticket
          # dalle mani della persona che nel frattempo lo sta lavorando (CYRA-293).
          lease = @workflow.ticket.agent_lease
          lease.destroy! if lease && !lease.human?
          @workflow.attempts.status_running.update_all(status: Agents::Attempt.statuses.fetch("cancelled"),
                                                       finished_at: Time.current, updated_at: Time.current)
          @workflow.update!(cancelled_by: @actor, cancelled_at: Time.current, cancellation_reason: @reason)
          Agents::PullRequestOperation.request!(@workflow, "closed")
        end
        give_status_back
        Result.ok(@workflow)
      end

      private

      def authorized?
        @workflow.organization.memberships.find_by(account: @actor)&.role.in?(%w[admin owner])
      end

      # CYRA-1050 — the in-progress status the run put on the ticket goes back to open, unless a person holds it.
      # CYRA-1375 — once the code is verified in staging it goes to review instead: accepting resumes the release.
      def give_status_back
        ticket = @workflow.ticket
        return if ticket.agent_lease&.human?
        return unless ticket.status&.category_in_progress? && !ticket.status.review_gate?

        statuses = @workflow.organization.ticket_statuses.active
        status = @workflow.release_interrupted? ? statuses.review_gates.ordered.first : statuses.category_open.ordered.first
        return if status.nil? || (@workflow.closer_staging_verified_at? && !@workflow.release_interrupted?)

        Ticketing::ChangeStatus.call(organization: @workflow.organization, ticket:, status_id: status.id,
                                     channel: :workflow, actor: @actor)
      end

      def forbidden
        Result.err(AppError.new("Non puoi annullare questa automazione",
                                code: "R403-WORKFLOW-002", status: :forbidden))
      end

      def invalid
        Result.err(AppError.new("La motivazione è obbligatoria", code: "R422-WORKFLOW-002"))
      end
    end
  end
end
