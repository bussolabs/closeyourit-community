# frozen_string_literal: true

module Agents
  module Attempts
    class TicketCosts
      Row = Data.define(:runtime, :model, :attempts, :priced, :usd, :seconds, :tokens, :metered)
      Report = Data.define(:rows, :interventions, :ci_seconds) do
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
        Report.new(rows, events.count, ci_time(ticket, finished))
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
