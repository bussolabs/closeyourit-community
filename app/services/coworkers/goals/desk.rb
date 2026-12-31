# frozen_string_literal: true

module Coworkers
  module Goals
    # Work of approved goals for the paired Mac, one task at a time. The caller locks the device and the API session.
    class Desk < ApplicationService
      KEYS = { take: %w[attempt_id], keep: %w[attempt_id], report: %w[attempt_id evidence learned note outcome] }.freeze
      HISTORY = 6

      def initialize(device:, operation:, input:)
        @device = device
        @operation = operation
        @input = input
      end

      def call
        return conflict unless Rails.env.local? && !Coworkers.remote? && @device.purpose == "mac" && !@device.revoked_at?
        return conflict unless @input.keys.sort == KEYS.fetch(@operation) && uuid?(@input["attempt_id"])

        attempt = TaskAttempt.where(device_id: @device.id).find_by(id: @input["attempt_id"])
        @operation == :take ? take(attempt) : attempt ? send(@operation, attempt) : conflict
      end

      private

      def take(attempt)
        return attempt.live? ? Result.ok({ task: brief(attempt) }) : conflict if attempt

        Limits.lock_admission
        Rounds.sweep(@device)
        task = ready
        return Result.ok({ task: nil }) unless task && Limits.available?(@device.organization, "task")

        now = Time.current
        attempt = task.attempts.create!(id: @input["attempt_id"], puck_id: task.puck_id, device_id: @device.id, expires_at: now + TaskAttempt::TTL)
        task.update!(status: "working", waits_for: nil)
        Ticketing::Ticket.lock.find(task.ticket_id).update!(execution_claim_id: attempt.id, execution_claim_until: attempt.expires_at)
        Result.ok({ task: brief(attempt) })
      end

      def ready
        tasks = Task.joins(:goal).where(account_id: @device.account_id, organization_id: @device.organization_id, status: "open",
                                        project_id: visible, coworkers_goals: { status: "approved" })
                    .where.not(puck_id: nil).preload(:puck, :blockers, :attempts).order("coworkers_goals.decided_at", :position)
        fair(tasks.select(&:ready?))
      end

      # The team that has waited longest goes first, then the older goal. One busy team never holds another.
      def fair(tasks)
        served = TaskAttempt.joins(:task).where(coworkers_tasks: { team_id: tasks.map(&:team_id).uniq }).group(:team_id).maximum(:created_at)
        tasks.each_with_index.min_by { |task, index| [ served.fetch(task.team_id, Time.at(0)), index ] }&.first
      end

      def visible = Authorization::VisibleScope.new(account: @device.account, organization: @device.organization).projects.select(:id)

      def keep(attempt)
        task = attempt.task
        return conflict unless attempt.live? && task.goal.approved? && Projects::Project.where(id: visible).exists?(id: task.project_id)
        return conflict if attempt.created_at < TaskAttempt::LIMIT.ago

        attempt.update!(expires_at: Time.current + TaskAttempt::TTL)
        Ticketing::Ticket.find(task.ticket_id).update!(execution_claim_until: attempt.expires_at)
        Result.ok({ attempt_id: attempt.id })
      end

      def report(attempt)
        outcome, note, evidence = @input.values_at("outcome", "note", "evidence")
        task = Task.lock.find(attempt.task_id)
        return repeated(attempt, task, outcome) unless attempt.status == "working" || late?(attempt, task)

        result = Report.call(task:, attempt:, outcome:, note:, evidence:)
        return result if result.err?

        Knowledge::Learn.call(attempt:, learned: @input["learned"]) if outcome == "delivered"

        Rounds.call(goal: task.goal)
        receipt(attempt, task)
      end

      # The Mac was cut off after finishing. Its work still counts while nobody took the task again.
      def late?(attempt, task)
        attempt.status == "lost" && %w[open blocked].include?(task.status) && task.attempts.max_by(&:created_at) == attempt
      end

      def repeated(attempt, task, outcome) = attempt.status == outcome ? receipt(attempt, task) : conflict
      def receipt(attempt, task) = Result.ok({ attempt_id: attempt.id, outcome: attempt.status, status: task.reload.status })

      def brief(attempt)
        task = Task.preload(:puck, :blockers, :goal, ticket: :project, events: :puck, attempts: :puck).find(attempt.task_id)
        { attempt_id: attempt.id, task: task.ticket.code, project_id: task.project_id, title: task.title, outcome: task.outcome, folder: task.folder,
          goal: { title: task.goal.title, outcome: task.goal.outcome, other_tasks: task.goal.tasks.where.not(id: task.id).order(:position).pluck(:title) }, name: task.puck.name, instructions: task.puck.instructions,
          rules: KnowledgeEntry.followed_by(team_id: task.team_id, project_id: task.project_id).map { |row| { title: row.title, body: row.body } },
          memory: task.puck.learned_memory(task.puck.projects.ids),
          after: task.blockers.map { |blocker| { title: blocker.title, status: blocker.status } }, history: task.history.last(HISTORY) }
      end

      def uuid?(value) = value.is_a?(String) && Assignments::Claim::UUID.match?(value)

      def conflict
        Result.err(AppError.new("Task unavailable", code: "R409-COWORKERS-064", status: :conflict))
      end
    end
  end
end
