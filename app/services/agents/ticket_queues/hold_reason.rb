# frozen_string_literal: true

module Agents
  module TicketQueues
    # CYRA-1391 — why an open allowed ticket is not offered to the machines, read from the queue's own filters
    # (Candidates#hold_reason), so the page and the queue cannot disagree. Nil when it is offered or not allowed.
    # A run with no ready phase says what it waits for: a stop, a plan to approve, an answer, or a step under way.
    class HoldReason
      def self.call(ticket:) = new(ticket).call

      # Only projects from the viewer's search can contribute. Batch the queue predicates by project.
      def self.counts(projects:)
        active = projects.reject(&:paused?).index_by(&:id)
        tickets = Ticketing::Ticket.joins(:status).where(project_id: active.keys, agent_eligibility: :allowed)
                                   .where.not(types_ticket_statuses: { category: Types::TicketStatus.categories.fetch("done") })
        groups = tickets.pluck(:project_id, :id).group_by(&:first)
        served = served_ids(active.values_at(*groups.keys))
        groups.flat_map do |project_id, rows|
          project = active.fetch(project_id)
          next Array.new(rows.size, :no_machine) unless served.include?(project_id)

          reasons = Candidates.new(project:, host: nil).held_ids(rows.map(&:last))
          waiting = reasons.select { |_, reason| reason == :no_ready_phase }.keys
          Agents::Workflow.where(ticket_id: waiting).preload(:clarifications).each do |workflow|
            reasons[workflow.ticket_id] = waiting_for(workflow)
          end
          reasons.values
        end.tally
      end

      # CYRA-1402 — the round of questions a triage still in progress waits on: nil once answered or past triage.
      def self.open_round(workflow)
        return unless workflow&.triage_started_at? && !workflow.triaged_at?

        if workflow.clarifications.loaded?
          return workflow.clarifications.reject(&:answered_at?).max_by(&:created_at)
        end

        workflow.clarifications.where(answered_at: nil).order(created_at: :desc).first
      end

      def initialize(ticket)
        @ticket = ticket
      end

      def call
        return unless @ticket.agent_eligibility_allowed?
        return if @ticket.status&.category_done?
        return :no_machine unless self.class.served?(@ticket.project)

        reason = Candidates.new(project: @ticket.project, host: nil).hold_reason(@ticket.id)
        reason == :no_ready_phase ? self.class.waiting_for(@ticket.agent_workflow) : reason
      end

      # A project the machines can open: a repository, and at least one machine of the organization that sees it.
      def self.served?(project) = served_ids([ project ]).include?(project.id)

      def self.served_ids(projects)
        projects.select(&:github_repository).group_by(&:organization_id).flat_map do |organization_id, group|
          ids = group.map(&:id)
          Agents::Host.where(organization_id:).includes(:service_account, :organization).flat_map do |host|
            Agents::Hosts::ProjectScope.new(host:).projects.where(id: ids).pluck(:id)
          end
        end.to_set
      end

      def self.waiting_for(workflow)
        return :run_closed if workflow.cancelled_at? || workflow.completed_at?
        return :stopped if workflow.blocked_at?
        return :plan_awaiting_approval if workflow.planned_at? && !workflow.approved_at?
        return :awaiting_answer if open_round(workflow)

        :step_running
      end
    end
  end
end
