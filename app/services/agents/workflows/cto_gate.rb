# frozen_string_literal: true

module Agents
  module Workflows
    module CtoGate
      private

      def effective_cto
        @workflow.project.effective_cto
      end

      # CYRA-1374 — the effective CTO, or the ticket's reviewer where the project lets the reviewer decide.
      def authorized_cto?
        actor = @actor
        actor.is_a?(Accounts::Account) && actor.human? && @workflow.ticket.automation_decider?(actor) &&
          actor.member_of_organization?(@workflow.organization.id) &&
          Authorization::VisibleScope.new(account: actor, organization: @workflow.organization)
                                     .projects.exists?(@workflow.project.id)
      end

      def forbidden
        Result.err(AppError.new("Solo il CTO effettivo può decidere sul piano",
                                code: "R403-WORKFLOW-001", status: :forbidden))
      end
    end
  end
end
