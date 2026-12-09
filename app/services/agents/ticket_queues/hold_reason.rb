# frozen_string_literal: true

module Agents
  module TicketQueues
    # CYRA-1391 — why an open allowed ticket is not offered to the machines, read from the queue's own filters
    # (Candidates#hold_reason), so the page and the queue cannot disagree. Nil when it is offered or not allowed.
    # A run with no ready phase says what it waits for: a stop, a plan to approve, an answer, or a step under way.
    class HoldReason
      def self.call(ticket:) = new(ticket).call

      # CYRA-1402 — the round of questions a triage still in progress waits on: nil once answered or past triage.
      def self.open_round(workflow)
        return unless workflow&.triage_started_at? && !workflow.triaged_at?

        workflow.clarifications.where(answered_at: nil).order(created_at: :desc).first
      end

      def initialize(ticket)
        @ticket = ticket
      end

      def call
        return unless @ticket.agent_eligibility_allowed?
        return if @ticket.status&.category_done?
        return :no_machine unless served?

        reason = Candidates.new(project: @ticket.project, host: nil).hold_reason(@ticket.id)
        reason == :no_ready_phase ? waiting_for : reason
      end

      private

      # A project the machines can open: a repository, and at least one machine of the organization that sees it.
      def served?
        project = @ticket.project
        return false unless project.github_repository

        Agents::Host.where(organization_id: project.organization_id).includes(:service_account, :organization)
                    .any? { |host| Agents::Hosts::ProjectScope.new(host:).allows?(project) }
      end

      def waiting_for
        workflow = @ticket.agent_workflow
        return :run_closed if workflow.cancelled_at? || workflow.completed_at?
        return :stopped if workflow.blocked_at?
        return :plan_awaiting_approval if workflow.planned_at? && !workflow.approved_at?
        return :awaiting_answer if self.class.open_round(workflow)

        :step_running
      end
    end
  end
end
