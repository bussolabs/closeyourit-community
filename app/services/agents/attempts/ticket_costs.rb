# frozen_string_literal: true

module Agents
  module Attempts
    class TicketCosts
      KEYS = %w[minutes hourly machine_hour ci_minute].freeze
      Row = Data.define(:runtime, :model, :attempts, :priced, :usd, :seconds, :tokens, :metered)
      Report = Data.define(:rows, :interventions, :ci_seconds, :inputs) do
        def estimate
          rates = inputs.transform_values(&:to_d)
          amounts = {
            human: (rates["minutes"] * rates["hourly"] / 60 if rates["minutes"] && rates["hourly"]),
            machine: (rates["machine_hour"] * rows.sum(&:seconds) / 3600 if rates["machine_hour"]),
            ci: (rates["ci_minute"] * ci_seconds / 60 if rates["ci_minute"] && ci_seconds)
          }
          complete = amounts.values.none?(&:nil?) && rows.all? { |row| row.priced == row.attempts }
          amounts.merge(complete ? :estimate : :partial => [ total, *amounts.values ].compact.presence&.sum)
        end

        def total = rows.filter_map(&:usd).presence&.sum
      end

      def self.call(ticket:, attempts:)
        finished = attempts.select(&:finished_at)
        return if finished.empty?

        rows = finished.group_by { |a| [ a.runtime, a.model.presence || a.work_model.presence ] }.map do |(runtime, model), group|
          costs = group.filter_map(&:cost_usd)
          seconds = group.sum { |a| [ a.finished_at - a.started_at, 0 ].max }.round
          usage = group.filter_map(&:token_usage)
          tokens = usage.sum { |u| u.fetch("input_tokens") + u.fetch("output_tokens") }
          Row.new(runtime, model, group.size, costs.size, costs.presence&.sum, seconds, tokens, usage.size)
        end
        events = ticket.events.joins(:actor).where(action: Agents::Numbers::Interventions::ACTIONS,
                                                 accounts: { kind: Accounts::Account.kinds.fetch("human") })
        Report.new(rows, events.count, ci_time(ticket, finished), ticket.agent_workflow.cost_inputs)
      end

      def self.compare(projects:, since:)
        model = Arel.sql("COALESCE(NULLIF(agents_attempts.model, ''), agents_attempts.work_model)")
        Agents::Attempt.joins(workflow: :ticket).where(ticketing_tickets: { project_id: projects.map(&:id) },
          agents_workflows: { completed_at: since..Time.current }).where.not(finished_at: nil)
          .group(:runtime, model).order(:runtime, model)
          .pluck(:runtime, model, Arel.sql("COUNT(DISTINCT workflow_id)"), Arel.sql("COUNT(*)"),
                 Arel.sql("COUNT(cost_usd)"), Arel.sql("AVG(cost_usd)"))
      end

      def self.ci_time(ticket, attempts)
        heads = attempts.filter_map { |a| a.observed_head_sha.presence if a.phase == "autopilot" }.uniq
        return if heads.empty?

        Github::CiJobRun.joins(ci_job: :repository)
                        .where(head_sha: heads, github_repositories: { project_id: ticket.project_id })
                        .where("github_ci_job_runs.completed_at >= github_ci_job_runs.started_at")
                        .pick(Arel.sql("SUM(EXTRACT(EPOCH FROM (github_ci_job_runs.completed_at - github_ci_job_runs.started_at)))"))&.round
      end
    end
  end
end
