# frozen_string_literal: true

module Coworkers
  module Goals
    # Facts in, next step out. After every event and at every look of the Mac, each open task is being done,
    # can start, or names who must answer. Nothing here asks a model.
    class Rounds < ApplicationService
      LADDER = %w[lead director owner].freeze
      # A lead that answers without touching the task is asked once more.
      SILENT = { "lead" => 2, "director" => 1 }.freeze

      def self.sweep(device)
        Goal.where(account_id: device.account_id, organization_id: device.organization_id, status: "approved")
            .preload(:organization, :account).order(:id).lock.each do |goal|
          call(goal:)
        end
      end

      def initialize(goal:)
        @goal = goal
      end

      def call
        return Result.ok(@goal) unless @goal.approved?

        load
        lost
        released
        divided
        return finish if @tasks.all?(&:closed?)

        @leaves.reject(&:closed?).group_by(&:team_id).each { |team_id, tasks| settle(team_id, tasks) }
        Result.ok(@goal)
      end

      private

      def load
        @tasks = Task.where(goal_id: @goal.id).order(:position).preload(:puck, :blockers, :events, :attempts).to_a
        parents = @tasks.filter_map(&:parent_id).to_set
        @parents, @leaves = @tasks.partition { |task| parents.include?(task.id) }
      end

      def lost
        @leaves.select { |task| task.status == "working" }.each do |task|
          attempt = task.attempts.find { |item| item.status == "working" }
          Report.lose(task, attempt) unless attempt&.live?
        end
      end

      # The task of a suspended role goes back to the lead. A project taken from the team waits for the person.
      def released
        links = Connections::CoworkerProject.where(team_id: @leaves.map(&:team_id)).pluck(:team_id, :project_id)
        @leaves.select { |task| task.status == "open" }.each do |task|
          task.update!(puck: nil) if task.puck && !task.puck.role_enabled?
          task.update!(status: "blocked", waits_for: "owner") unless links.include?([ task.team_id, task.project_id ])
        end
      end

      def divided
        @parents.reject(&:closed?).each do |parent|
          parts = @leaves.select { |task| task.parent_id == parent.id }
          next unless parts.all?(&:closed?)

          parent.update!(status: parts.any? { |task| task.status == "done" } ? "done" : "cancelled")
          Close.call(task: parent, account: @goal.account)
        end
      end

      # The lead is called once, when nothing is left to do without a decision.
      def settle(team_id, tasks)
        open = tasks.select(&:pending_decision?)
        forgotten = tasks.select { |task| task.status == "open" && task.puck.nil? }
        return if (open + forgotten).empty?
        return if forgotten.empty? && tasks.any? { |task| task.status == "working" || task.ready? }

        lead_id = Rooms::Routing.root_id(@goal.organization, team_id)
        (open + forgotten).group_by { |task| task.judge(lead_id) }.each { |judge, asked| ask(lead_id, asked, judge) }
      end

      def ask(lead_id, tasks, judge)
        return if tasks.all? { |task| task.waits_for == "owner" }

        return if Turn.waiting.exists?(goal_id: @goal.id, puck_id: [ lead_id, nil ])

        level = level_for(lead_id, tasks, judge)
        tasks.reject { |task| task.waits_for == "owner" }.each do |task|
          # A task nobody took also needs the person's answer, so it stops like any other question.
          task.update!(waits_for: level, status: level == "owner" && task.status == "open" ? "blocked" : task.status)
        end
        Turn.open_work(@goal, puck_id: level == "lead" ? lead_id : nil) unless level == "owner"
      end

      # Every answer that changed something starts the count again. Tries without an end reach the person.
      def level_for(lead_id, tasks, judge)
        return "owner" if tasks.any?(&:worn_out?)

        since = tasks.flat_map { |task| task.events.map(&:created_at) + task.attempts.filter_map(&:finished_at) }.max || @goal.decided_at
        ended = Turn.where(goal_id: @goal.id).where.not(status: "waiting").where("created_at >= ?", since).pluck(:puck_id, :status)
        LADDER.drop(LADDER.index(judge)).find do |level|
          next true if level == "owner"
          next false if level == "lead" && lead_id.nil?

          mine = ended.select { |puck_id, _| puck_id == (level == "lead" ? lead_id : nil) }
          mine.none? { |_, status| status == "failed" } && mine.size < SILENT.fetch(level)
        end
      end

      def finish
        @goal.update!(status: @tasks.any? { |task| task.status == "done" } ? "completed" : "stopped")
        Result.ok(@goal)
      end
    end
  end
end
