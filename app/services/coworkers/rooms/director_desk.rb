# frozen_string_literal: true

module Coworkers
  module Rooms
    # Turns of the director and of team leads. The caller locks the device and the API session.
    class DirectorDesk < ApplicationService
      HISTORY = 10
      EXCERPT = 2_000
      LIMIT = 8_000

      def initialize(device:, operation:, input:)
        @device = device
        @operation = operation
        @input = input
      end

      def call
        return conflict unless Coworkers.macs? && @device.purpose == "mac" && !@device.revoked_at?
        return invalid unless uuid?(@input["attempt_id"])

        @operation == :turn ? take : answer
      end

      private

      def turns = Turn.where(device_id: @device.id, account_id: @device.account_id, organization_id: @device.organization_id)

      def take
        return invalid unless @input.keys == [ "attempt_id" ]

        Goals::Rounds.sweep(@device)
        # The caller locked the device, so nobody else changes this list meanwhile.
        turns.waiting.left_joins(:message).merge(Chat::Message.kept).order(:created_at, :id).ids.each do |id|
          turn = turns.lock.find(id)
          # A resent request gets the same work. A person's messages are answered in order, one at a time.
          return Result.ok({ turn: brief(turn) }) if turn.leased? && turn.attempt_id == @input["attempt_id"]
          return Result.ok({ turn: nil }) if turn.leased?
          next turn.update!(status: "failed") if turn.attempts >= Turn::ATTEMPTS || !current?(turn)

          turn.update!(attempt_id: @input["attempt_id"], attempts: turn.attempts + 1, offered_until: Turn::LEASE.from_now)
          return Result.ok({ turn: brief(turn) })
        end
        Result.ok({ turn: nil })
      end

      def answer
        reply, commands = @input.values_at("reply", "commands")
        return invalid unless @input.keys.sort == %w[attempt_id commands reply turn_id] && uuid?(@input["turn_id"])
        return invalid unless commands.is_a?(Array) && readable?(reply)

        turn = turns.lock.find_by(id: @input["turn_id"])
        return conflict unless turn && turn.attempt_id == @input["attempt_id"]
        return turn.reply == reply ? Result.ok(receipt(turn)) : conflict if turn.status == "answered"
        return conflict unless turn.status == "waiting" && turn.leased?

        # The changes and the reply that describes them are saved together or not at all.
        applied = apply(turn, commands)
        return applied if applied.err?

        turn.update!(status: "answered", reply:, answered_at: Time.current, offered_until: nil)
        Goals::Rounds.sweep(@device)
        Result.ok(receipt(turn))
      end

      def apply(turn, commands)
        return Knowledge::LeadReview.call(turn:, commands:) if turn.review?

        Teams::Direct.call(message: turn.message, turn: turn.goal && turn, commands:, actor: turn.puck)
      end

      def readable?(reply) = reply.is_a?(String) && reply.length <= LIMIT && reply.strip.present? && !reply.include?("\0")

      def current?(turn)
        return false if turn.goal_id && !turn.goal.approved?
        return false if turn.review? && turn.knowledge_entry.status != "pending"

        turn.puck_id.nil? || Routing.root_id(@device.organization, turn.puck.team_id) == turn.puck_id
      end

      def brief(turn)
        return { id: turn.id, role: "reviewer", offered_until: turn.offered_until.utc.iso8601, **Knowledge::LeadReview.brief(turn) } if turn.review?

        { id: turn.id, role: turn.puck_id ? "lead" : "director", **goal(turn), message: turn.message&.body, **files(turn), history: history(turn),
          offered_until: turn.offered_until.utc.iso8601, **(turn.puck_id ? squad(turn.puck) : { teams:, **projects, **stuck(turn) }) }
      end

      # Only the person's own Mac reads them, for the plan of the same person. A video is named, never sent.
      def files(turn)
        rows = turn.message ? turn.message.room_files.to_a : []
        return {} if rows.empty?

        payloads = RoomFile.readable.where(id: rows.map(&:id)).pluck(:id, :payload).to_h
        { files: rows.map { |file| { name: file.filename, type: file.content_type, data: payloads[file.id]&.then { |bytes| [ bytes ].pack("m0") } } } }
      end

      def squad(lead)
        roles = lead.team.roles.where(role_enabled: true).where.not(id: lead.id).preload(:projects).order(:name)
        { tasks: tasks(team_id: lead.team_id), team: lead.team.name, name: lead.name, instructions: lead.instructions, projects: keys(lead.projects),
          memory: lead.learned_memory(lead.projects.ids),
          roles: roles.map { |role| { name: role.name, projects: keys(role.projects) } } }
      end

      def stuck(turn) = turn.goal ? { tasks: tasks(goal_id: turn.goal_id) } : {}

      def goal(turn) = turn.goal ? { goal: { title: turn.goal.title, outcome: turn.goal.outcome } } : {}

      def tasks(**scope)
        Goals::Shape.tasks(account: @device.account, **scope).where.not(status: %w[done cancelled]).limit(50).map do |task|
          { task: task.ticket.code, title: task.title, outcome: task.outcome, folder: task.folder, status: task.status, role: task.puck&.name, waits_for: task.waits_for,
            **delivery(task), part_of: task.parent_id && code(task.parent_id), after: task.blockers.map { |blocker| { title: blocker.title, status: blocker.status } }, history: task.history.last(6) }
        end
      end

      # What the Mac needs to run the tests again before anybody judges. It keeps this from the model.
      def delivery(task)
        return {} unless task.status == "delivered"

        last = task.attempts.last
        { delivery: { attempt_id: last.id, project_id: task.project_id, files: last.evidence["files"].map { |file| file.slice("path", "digest") } } }
      end

      def code(id) = Task.preload(ticket: :project).find(id).ticket.code

      def keys(projects) = projects.select { |project| visible_ids.include?(project.id) }.map(&:key).sort

      def history(turn)
        rows = turns.where(status: "answered", puck_id: turn.puck_id).where.not(id: turn.id).joins(:message).merge(Chat::Message.kept)
                    .order(answered_at: :desc).limit(HISTORY).pluck(:message_id, "chat_messages.body", :reply).reverse
        names = RoomFile.where(message_id: rows.map(&:first)).order(:position).pluck(:message_id, :filename).group_by(&:first)
        rows.map do |id, message, reply|
          { message: message.to_s.first(EXCERPT), reply: reply.first(EXCERPT), files: names[id]&.map(&:last) }.compact
        end
      end

      def teams
        member = Connections::CoworkerMembership.internal(@device.organization).where(account_id: @device.account_id)
        Team.where(id: Connections::CoworkerMembership.where(membership: member).select(:team_id))
            .preload(:roles, :projects).order(:name).map do |team|
          { name: team.name, projects: keys(team.projects),
            roles: team.roles.select(&:role_enabled?).map(&:name).sort }
        end
      end

      # The Mac matches the identifiers with its own folders and keeps them from the model.
      def projects
        given = Connections::CoworkerProject.where(team_id: Team.where(organization: @device.organization).select(:id)).select(:project_id)
        Projects::Project.where(id: given).where(id: visible_ids.to_a).order(:key).pluck(:key, :id, :name)
          .then { |rows| { project_ids: rows.to_h { |key, id, _| [ key, id ] }, project_names: rows.to_h { |key, _, name| [ key, name ] } } }
      end

      def visible_ids
        @visible_ids ||= Authorization::VisibleScope.new(account: @device.account, organization: @device.organization).projects.ids.to_set
      end

      def receipt(turn)
        return { turn_id: turn.id, status: turn.status, changes: [ Knowledge::LeadReview.outcome(turn) ] } if turn.review?

        changes = TeamChange.where(turn.goal_id ? { turn_id: turn.id } : { message_id: turn.message_id }).order(:position)
        { turn_id: turn.id, status: turn.status, changes: changes.map { |row| { action: row.action, status: row.status, refusal: row.refusal } } }
      end

      def uuid?(value) = value.is_a?(String) && Assignments::Claim::UUID.match?(value)

      def invalid
        Result.err(AppError.new("Invalid director answer", code: "R422-COWORKERS-043"))
      end

      def conflict
        Result.err(AppError.new("Director turn unavailable", code: "R409-COWORKERS-043", status: :conflict))
      end
    end
  end
end
