# frozen_string_literal: true

module Coworkers
  module Goals
    # Why each task moves or waits, read from saved facts. What the facts cannot prove is "unknown", never "fine".
    # Open goals always show, however old; the days limit only the finished ones.
    class Overview
      STATES = %w[proposed ready working waiting verified cancelled unknown].freeze
      DAYS = [ 7, 30 ].freeze

      # `reason` is a key with its values; `who` is a level (owner, lead, director) or the name of a Puck.
      Row = Data.define(:task, :state, :reason, :details, :who, :name) do
        def attempt = task.attempts.last
        def since = [ task.updated_at, attempt&.finished_at || attempt&.created_at ].compact.max
      end

      attr_reader :rows

      def initialize(account:, organization:, projects:, days: DAYS.first, team_id: nil)
        @account = account
        @organization = organization
        @projects = projects
        @days = DAYS.include?(days) ? days : DAYS.first
        @team_id = team_id
        @rows = leaves.map { |task| row(task) }
      end

      attr_reader :days

      def counts = @counts ||= STATES.index_with(0).merge(rows.map(&:state).tally)

      # Answers given by the person after the approval. A Puck's decision always carries its name.
      def interventions
        rows.sum { |row| row.task.events.count { |event| event.actor_puck_id.nil? && %w[reopened accepted cancelled].include?(event.kind) } }
      end

      # Tickets of the teams' projects that no goal covers: open, but nobody allowed the Puckies to take them.
      def unassigned_tickets
        linked = Connections::CoworkerProject.joins(:team).where(coworkers_teams: { organization_id: @organization.id }, project_id: @projects.select(:id))
        linked = linked.where(team_id: @team_id) if @team_id
        Ticketing::Ticket.joins(:status).where(project_id: linked.select(:project_id)).merge(Types::TicketStatus.category_open)
                         .where.not(id: Task.where.not(ticket_id: nil).select(:ticket_id)).count
      end

      def mac_online?
        Device.macs.live.where(account: @account, organization: @organization).any?(&:online?)
      end

      private

      def leaves
        scope = Task.joins(:goal).where(organization_id: @organization.id, account_id: @account.id, project_id: @projects.select(:id))
                    .where(coworkers_goals: { account_id: @account.id })
                    .merge(Goal.where(status: %w[proposed approved]).or(Goal.where(status: %w[completed stopped], decided_at: @days.days.ago..)))
                    .where.not(id: Task.where.not(parent_id: nil).select(:parent_id))
        scope = scope.where(team_id: @team_id) if @team_id
        scope.preload(:goal, :team, :project, :puck, :events, blockers: :puck, attempts: :puck, ticket: :project).order(updated_at: :desc, id: :asc).to_a
      end

      def row(task)
        state, reason, (who, name), details = read(task)
        Row.new(task:, state:, reason:, details: details || {}, who:, name:)
      end

      def read(task)
        return [ "unknown", :halted, "owner" ] unless task.closed? || task.goal.proposed? || task.goal.approved?

        case task.status
        when "proposed" then [ "proposed", :proposed, "owner" ]
        when "cancelled" then [ "cancelled", :cancelled, nil ]
        when "done" then proven?(task) ? [ "verified", :verified, nil ] : [ "unknown", :unproven, "owner" ]
        when "working" then running(task)
        when "open" then open(task)
        else asked(task)
        end
      end

      def proven?(task) = task.attempts.any? { |attempt| attempt.status == "delivered" && attempt.evidence.present? }

      def running(task)
        task.attempts.last&.live? ? [ "working", :working, [ "puck", task.puck&.name ] ] : [ "unknown", :silent, "owner" ]
      end

      def open(task)
        waiting = task.blockers.reject(&:closed?)
        return [ "waiting", :after, holder(waiting.first), { titles: waiting.map(&:title).to_sentence } ] if waiting.any?
        return [ "waiting", :nobody, task.waits_for || "lead" ] if task.puck.nil?
        return [ "waiting", :suspended, "lead", { name: task.puck.name } ] unless task.puck.role_enabled?

        [ "ready", :ready, [ "puck", task.puck.name ] ]
      end

      # The first task that holds this one says who can move both.
      def holder(blocker)
        return [ blocker.waits_for ] if blocker.waits_for

        blocker.puck ? [ "puck", blocker.puck.name ] : [ "lead" ]
      end

      def asked(task) = [ "waiting", task.status == "delivered" ? :review : :question, task.waits_for || "lead" ]
    end
  end
end
