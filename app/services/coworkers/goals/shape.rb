# frozen_string_literal: true

module Coworkers
  module Goals
    # What a team lead does with the tasks of approved goals, or the director with one goal its lead could not move.
    # Teams::Direct has locked the team and checked who is asking.
    class Shape < ApplicationService
      FIELDS = %w[after folder outcome role title].freeze
      LIMIT = 10
      # Reserved work is never pulled from under the Puck doing it.
      MOVABLE = %w[open delivered blocked failed].freeze
      CORRECTIONS = 2
      Refused = Class.new(StandardError)

      # The tasks a lead can see and act on, by ticket code.
      def self.tasks(account:, **scope)
        Task.joins(:goal).where(**scope, account_id: account.id, coworkers_goals: { status: "approved" })
            .preload(:puck, :blockers, ticket: :project, events: :puck, attempts: :puck).order("coworkers_goals.created_at", :position)
      end

      def initialize(lead:, account:, command:, goal: nil)
        @lead = lead
        @goal = goal
        @team = lead&.team
        @account = account
        @command = command
      end

      def call
        Task.transaction(requires_new: true) do
          @task = find_task
          case @command["action"]
          when "assign_task" then assign(@task, role(@command["role"]))
          when "divide_task" then divide
          when "cancel_task" then cancel
          when "accept_task" then accept
          when "resume_task" then resume
          end
          Result.ok(@task)
        end
      rescue Refused => error
        Result.err(AppError.new(error.message, code: "R422-COWORKERS-063"))
      rescue ActiveRecord::RecordInvalid
        Result.err(AppError.new("invalid", code: "R422-COWORKERS-063"))
      end

      private

      def find_task
        found = self.class.tasks(account: @account, **(@lead ? { team_id: @team.id } : { goal_id: @goal.id })).find { |task| task.ticket&.code == @command["task"] }
        raise Refused, "task_unavailable" unless found

        task = Task.lock.find(found.id)
        raise Refused, "task_in_progress" if task.status == "working"
        raise Refused, "task_unavailable" unless MOVABLE.include?(task.status)

        task
      end

      def role(name)
        raise Refused, "invalid" unless name.is_a?(String)

        found = @team.roles.where(role_enabled: true).where("lower(name) = lower(?)", name.strip).limit(2).to_a
        raise Refused, "role_unavailable" unless found.one?

        found.first
      end

      def assign(task, puck)
        raise Refused, "invalid" if Task.exists?(parent_id: task.id)
        raise Refused, "project_unavailable" unless puck.projects.exists?(id: task.project_id)

        task.update!(puck:, status: "open", waits_for: nil)
        task.events.create!(kind: "assigned", actor_puck_id: @lead.id, puck_id: puck.id, note: @command["reason"])
      end

      # The parts stay inside the approved folder. The divided task closes when all of them do.
      def divide
        parts = @command["tasks"]
        raise Refused, "invalid" unless parts.is_a?(Array) && parts.size.between?(2, LIMIT)
        raise Refused, "invalid" if @task.parent_id || Task.exists?(parent_id: @task.id)

        goal = @task.goal
        @written = {}
        first = goal.tasks.maximum(:position) + 1
        waits = TaskLink.where(task_id: @task.id).pluck(:blocker_id)
        parts.each_with_index { |fields, index| write(goal, fields, first + index, waits) }
        @task.update!(puck: nil, status: "open", waits_for: nil)
        @task.events.create!(kind: "divided", actor_puck_id: @lead.id, note: @command["reason"])
      end

      def write(goal, fields, position, waits)
        raise Refused, "invalid" unless fields.is_a?(Hash) && fields.keys.sort == FIELDS && fields["after"].is_a?(Array)
        raise Refused, "invalid" unless fields.values_at("title", "outcome", "folder").all?(String)
        raise Refused, "outside_goal" unless fields["folder"] == @task.folder || fields["folder"].start_with?("#{@task.folder}/")

        name = fields["title"].strip
        raise Refused, "invalid" if @written.key?(name)

        blockers = waits + fields["after"].uniq.map { |title| @written[title]&.id || raise(Refused, "invalid") }
        part = goal.tasks.create!(organization_id: goal.organization_id, account_id: goal.account_id, team: @team, project: @task.project,
                                  parent_id: @task.id, author_puck_id: @lead.id, position:, title: name, outcome: fields["outcome"].strip,
                                  folder: fields["folder"])
        blockers.uniq.each { |blocker_id| part.links.create!(blocker_id:) }
        Open.call(task: part, goal:, account: @account, organization: @team.organization)
        assign(part, role(fields["role"]))
        @written[name] = part
      end

      # Whoever judges is never who did the work, and the Mac has just run the tests again on that delivery.
      def accept
        raise Refused, "nothing_delivered" unless @task.status == "delivered"

        last = @task.attempts.reload.last
        raise Refused, "own_work" if last.puck_id == @lead&.id
        raise Refused, "not_checked" unless checked?(last)

        @task.update!(status: "done", waits_for: nil)
        @task.events.create!(kind: "accepted", actor_puck_id: @lead&.id, note: @command["reason"])
        Close.call(task: @task, account: @account)
      end

      def checked?(attempt)
        check = @command["check"]
        return false unless check.is_a?(Hash) && check.keys.sort == %w[attempt_id examples failures] && check["attempt_id"] == attempt.id

        check["examples"].is_a?(Integer) && check["examples"].positive? && check["failures"] == 0
      end

      # The reason is the instruction the same Puck reads before trying again.
      def resume
        raise Refused, "role_unavailable" unless @task.puck&.role_enabled?
        raise Refused, "invalid" if @task.status == "open"

        # Two corrections did not settle it. The person reads what is still wrong and decides.
        stuck = @task.status == "delivered" && @task.delivered_since_answer > CORRECTIONS
        @task.update!(stuck ? { status: "blocked", waits_for: "owner" } : { status: "open", waits_for: nil })
        @task.events.create!(kind: "resumed", actor_puck_id: @lead&.id, puck_id: @task.puck_id, note: @command["reason"])
      end

      # Whoever waited for it starts knowing it was cancelled. Its ticket closes with the reason.
      def cancel
        targets = [ @task, *Task.where(parent_id: @task.id).where.not(status: %w[done cancelled]).lock ]
        raise Refused, "task_in_progress" if targets.any? { |task| task.status == "working" }

        targets.each do |task|
          task.update!(status: "cancelled", waits_for: nil)
          task.events.create!(kind: "cancelled", actor_puck_id: @lead&.id, note: @command["reason"])
          Close.call(task:, account: @account)
        end
      end
    end
  end
end
