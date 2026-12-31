# frozen_string_literal: true

module Agents
  module DailySummaries
    # CYRA-1223 — the facts of one calendar day (midnight to midnight, Rome time, for every organization) in one
    # organization, as attributes of Agents::DailySummaryLine. Empty when the day has no news: waits alone do not
    # make a summary.
    #
    # Every fact of the day is read from a mark that a later step does not rewrite, so a run that comes late, or
    # a second run, finds the same day: the first attempt of a run (started), the ticket history (plans and
    # deliveries passed with no person), `completed_at` (workflow completion), `blocked_at` (stops). Two readings are what
    # the work looks like when the summary is written, and say so: a stop is listed while the work is still
    # stopped, and the waits are the decisions open at that moment.
    #
    # «Without a person» is Agents::Numbers::PerProject's rule, the same signatures, so the number on top matches
    # the numbers page. A ticket a person closed with «mark as released» signs nothing and counts as without a
    # person there too: the line says a person marked it, and the page counts those apart.
    class Collect
      PLAN_RULES = {
        "plan_supporter_approved" => "supporter",
        "plan_council_approved" => "council",
        Agents::Plans::FastLane::ACTION_APPROVED => "fast_lane"
      }.freeze
      DELIVERY_ACTION = "autopilot_auto_approved"
      DELIVERY_RULE = "auto_approve"
      WAITING_PHASES = Agents::Workflows::PhaseResolver::HUMAN_GATED_PHASES
      # The same cap as the approvals queue: past it the list is an alarm, not a morning read.
      WAITING_CAP = Home::Approvals::Queue::CANDIDATE_CAP
      PROJECT = "ticketing_tickets.project_id"

      def self.call(...) = new(...).call

      def initialize(organization:, day:)
        @organization = organization
        @window = day.in_time_zone.all_day
      end

      def call
        news = started + plans_approved + deliveries_approved + released + blocked
        return [] if news.empty?

        stopped = news.filter_map { |line| line[:ticket_id] if line[:kind] == "blocked" }.to_set
        news + waiting.reject { |line| stopped.include?(line[:ticket_id]) }
      end

      private

      def workflows
        Agents::Workflow.joins(:ticket).where(ticketing_tickets: { project_id: @organization.projects.select(:id) })
      end

      def line(kind, ticket_id, project_id, occurred_at, **extra)
        { kind:, ticket_id:, project_id:, occurred_at:, phase: nil, reason: nil, hands_off: false,
          marked_by_person: false }.merge(extra)
      end

      # The run's first attempt fell in the day: re-triage after a clarification starts nothing new.
      def started
        first = Agents::Attempt.where(workflow_id: workflows.select(:id)).group(:workflow_id).minimum(:started_at)
                               .select { |_id, at| @window.cover?(at) }
        workflows.where(id: first.keys).pluck(:id, :ticket_id, PROJECT)
                 .map { |id, ticket_id, project_id| line("started", ticket_id, project_id, first[id]) }
      end

      def events(actions)
        Ticketing::Event.joins(:ticket).where(organization_id: @organization.id, action: actions, created_at: @window)
                        .order(:created_at, :id).pluck(:ticket_id, PROJECT, :action, :created_at)
      end

      def plans_approved
        events(PLAN_RULES.keys).map do |ticket_id, project_id, action, at|
          line("plan_approved", ticket_id, project_id, at, phase: PLAN_RULES.fetch(action))
        end
      end

      def deliveries_approved
        events(DELIVERY_ACTION).map do |ticket_id, project_id, _action, at|
          line("delivery_approved", ticket_id, project_id, at, phase: DELIVERY_RULE)
        end
      end

      def released
        done = workflows.where(completed_at: @window).order(:completed_at)
        hands_off = done.where(Agents::Numbers::PerProject::PERSON_SIGNATURES.index_with { nil }).pluck(:id).to_set
        marked = Agents::WorkflowProbe.where(workflow_id: done.select(:id))
                                      .where("agents_workflow_probes.evidence->>'closed_by' = 'human'")
                                      .distinct.pluck(:workflow_id).to_set
        done.pluck(:id, :ticket_id, PROJECT, :completed_at).map do |id, ticket_id, project_id, at|
          line("released", ticket_id, project_id, at, hands_off: hands_off.include?(id), marked_by_person: marked.include?(id))
        end
      end

      def blocked
        workflows.where(blocked_at: @window, cancelled_at: nil, completed_at: nil).order(:blocked_at)
                 .pluck(:ticket_id, PROJECT, :blocked_at, :blocked_phase, :blocked_reason)
                 .map do |ticket_id, project_id, at, phase, reason|
          line("blocked", ticket_id, project_id, at, phase:,
                                                     reason: reason&.truncate(Agents::DailySummaryLine::REASON_LENGTH))
        end
      end

      # The decisions open when the summary is written, through the phase chain every list reads.
      def waiting
        open = workflows.where(cancelled_at: nil, completed_at: nil).where.not(planned_at: nil)
                        .order(:updated_at).limit(WAITING_CAP).includes(:ticket).to_a
        failed = Agents::Workflows::PhaseResolver.failed_phases_by_workflow(open.map(&:id))
        open.filter_map do |workflow|
          phase = Agents::Workflows::PhaseResolver.phase(workflow, failed[workflow.id])
          next unless WAITING_PHASES.include?(phase)

          line("waiting", workflow.ticket_id, workflow.ticket.project_id, workflow.updated_at, phase:)
        end
      end
    end
  end
end
