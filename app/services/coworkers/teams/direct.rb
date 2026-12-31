# frozen_string_literal: true

module Coworkers
  module Teams
    # The only door to teams for the director (no actor) and for the current lead of a team.
    # Neither has a command that links a project: that stays a person's choice.
    class Direct < ApplicationService
      LIMIT = 10
      REASON = 500
      FIELDS = { "open_team" => %w[action lead name reason], "add_role" => %w[action instructions name projects reason],
                 "suspend_role" => %w[action reason role],
                 "plan_goal" => %w[action outcome reason tasks title],
                 "assign_task" => %w[action reason role task], "divide_task" => %w[action reason task tasks],
                 "cancel_task" => %w[action reason task], "accept_task" => %w[action check reason task],
                 "resume_task" => %w[action reason task] }.freeze
      DIRECTOR = %w[open_team plan_goal].freeze
      STUCK = %w[accept_task resume_task cancel_task plan_goal].freeze
      SHAPES = %w[assign_task divide_task cancel_task accept_task resume_task].freeze
      LEAD = (%w[add_role suspend_role plan_goal] + SHAPES).freeze
      Refused = Class.new(StandardError)

      def initialize(commands:, message: nil, actor: nil, turn: nil)
        @message = message
        @turn = turn
        @actor = actor
        @commands = commands
      end

      def call
        return invalid unless @commands.is_a?(Array) && @commands.size <= LIMIT

        TeamChange.transaction(requires_new: true) do
          source.lock!
          next unavailable unless authorized?

          previous = TeamChange.where(record_source).order(:position).to_a
          # The model may answer twice. Only the first accepted answer counts.
          Result.ok(previous.presence || @commands.each_with_index.map { |command, position| record(command, position) })
        end
      end

      private

      def source = @message || @turn
      def record_source = @message ? { message: @message } : { turn: @turn }

      def authorized?
        @account = @message ? @message.author : @turn.account
        @organization = source.organization
        return false unless @message ? written_here? : @turn.goal_id?
        return false if @actor && !leading?

        Authorization::Resolver.new(account: @account, organization: @organization).can?("organization.manage")
      end

      def written_here?
        return false if @message.deleted?

        channel = @actor ? "team-#{@actor.team_id}" : "director"
        entry = Rooms::Directory.new(account: @account, organization: @organization).find(channel)
        room = @message.conversation.contextable
        entry && room.is_a?(Room) && room.identity == entry.identity
      end

      # The team row is locked first, so the lead cannot change while its commands are applied.
      def leading?
        @team = Team.where(organization: @organization).lock.find_by(id: @actor.team_id)
        @team.present? && Rooms::Routing.root_id(@organization, @team.id) == @actor.id
      end

      def record(command, position)
        fields = begin
          { status: "applied", **apply(command) }
        rescue Refused => error
          { status: "refused", refusal: error.message }
        end
        details = command.is_a?(Hash) ? command : {}
        TeamChange.create!(organization: @organization, account: @account, **record_source, position:, actor_puck_id: @actor&.id,
                           action: text(details["action"], 40) || "unknown", reason: text(details["reason"], REASON), **fields)
      end

      def apply(command)
        raise Refused, "invalid" unless command.is_a?(Hash)
        action = command["action"]
        raise Refused, "not_allowed" unless (@actor ? LEAD : @turn ? STUCK : DIRECTOR).include?(action)
        raise Refused, "invalid" unless command.keys.sort == FIELDS.fetch(action) && text(command["reason"], REASON)

        case action
        when "open_team" then open_team(command["name"], command["lead"])
        when "plan_goal" then plan_goal(command)
        when "add_role" then add_role(command)
        when *SHAPES then shape(command)
        else suspend_role(command["role"])
        end
      end

      def open_team(name, lead)
        raise Refused, "invalid" unless name.is_a?(String) && lead.is_a?(Hash) && lead.keys.sort == %w[instructions name]
        # Manage returns the person's own team on retry. The director must never take over an existing one.
        raise Refused, "name_taken" if Team.exists?(organization: @organization, name: name.strip)

        TeamChange.transaction(requires_new: true) do
          team = manage(:create, name:)
          puck = manage(:add_role, team_id: team.id, name: lead["name"], instructions: lead["instructions"])
          { team_id: team.id, puck_id: puck.id }
        end
      end

      def plan_goal(command)
        result = Goals::Propose.call(account: @account, organization: @organization, message: @message, lead: @actor,
                                       **command.slice("title", "outcome", "tasks").symbolize_keys)
        raise Refused, result.error.message if result.err?

        { goal_id: result.value.id }
      end

      def shape(command)
        result = Goals::Shape.call(lead: @actor, account: @account, goal: @turn&.goal, command:)
        raise Refused, result.error.message if result.err?

        { task_id: result.value.id, goal_id: result.value.goal_id }
      end

      # The new role reports to its lead, which also keeps its projects within the lead's own.
      def add_role(command)
        name, keys = command.values_at("name", "projects")
        raise Refused, "invalid" unless name.is_a?(String) && keys.is_a?(Array) && keys.any? && keys.all?(String)
        raise Refused, "name_taken" if @team.roles.exists?([ "lower(name) = lower(?)", name.strip ])

        ids = @actor.projects.where(key: keys).ids
        raise Refused, "project_unavailable" unless ids.size == keys.uniq.size

        TeamChange.transaction(requires_new: true) do
          puck = manage(:add_role, team_id: @team.id, name:, instructions: command["instructions"], project_ids: ids)
          manage(:report_to, team_id: @team.id, puck_id: puck.id, supervisor_id: @actor.id, expected_version: @team.reload.hierarchy_version)
          { team_id: @team.id, puck_id: puck.id }
        end
      end

      def suspend_role(name)
        raise Refused, "invalid" unless name.is_a?(String)

        roles = @team.roles.where(role_enabled: true).where.not(id: @actor.id).where("lower(name) = lower(?)", name.strip).limit(2).ids
        raise Refused, "role_unavailable" unless roles.one?

        manage(:disable, refusal: "work_in_progress", team_id: @team.id, puck_id: roles.first, supervisor_id: @actor.id)
        { team_id: @team.id, puck_id: roles.first }
      end

      def manage(action, refusal: "invalid", **attributes)
        result = Manage.call(account: @account, organization: @organization, action:, **attributes)
        raise Refused, refusal if result.err?

        result.value
      end

      def text(value, limit)
        value.strip if value.is_a?(String) && value.strip.length.between?(1, limit)
      end

      def invalid
        Result.err(AppError.new("Invalid director commands", code: "R422-COWORKERS-041"))
      end

      def unavailable
        Result.err(AppError.new("Director request unavailable", code: "R404-COWORKERS-041", status: :not_found))
      end
    end
  end
end
