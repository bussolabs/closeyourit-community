# frozen_string_literal: true

module Coworkers
  # What the Mac app shows and lets its owner decide: the same facts, words and rules as the web pages.
  # The caller locks the device and the API session.
  class MacPanel < ApplicationService
    KEYS = { overview: [], room: %w[channel], say: %w[body token], decide: %w[decision goal_id], settle: %w[decision note task_id] }.freeze
    # Without a channel a message goes to the director, as the first version of the app expects.
    OPTIONAL = { room: %w[before], say: %w[channel input_files] }.freeze
    ROWS = 100
    TURN = "member.coworker_chat.director_turn"

    def initialize(device:, operation:, input:)
      @device = device
      @operation = operation
      @input = input
    end

    def call
      return unavailable unless Coworkers.macs? && @device.purpose == "mac" && !@device.revoked_at?
      return invalid unless (@input.keys - OPTIONAL.fetch(@operation, [])).sort == KEYS.fetch(@operation) && @input.except("input_files").values.compact.all?(String)

      I18n.with_locale(@device.account.effective_locale) { send(@operation) }
    end

    private

    def owner = { account: @device.account, organization: @device.organization }

    def overview
      history = Rooms::History.call(**owner, channel: "director")
      return history if history.err?

      page = history.value
      board = Goals::Overview.new(**owner, projects: Authorization::VisibleScope.new(**owner).projects)
      Result.ok({ organization: @device.organization.name, counts: board.counts, tasks: board.rows.first(ROWS).map { |row| task(row) },
                  goals: proposed, questions: questions(board), token: page.token, messages: page.messages.map { |message| said(message, page) } })
    end

    # Only the director and the lead of a team answer. A message to another colleague is kept, and nobody replies by itself.
    def room
      history = Rooms::History.call(**owner, channel: @input["channel"], before: @input["before"])
      return history if history.err?

      page = history.value
      Result.ok({ channel: page.entry.channel, title: page.entry.title, team: page.entry.team_name, favorite: page.entry.favorite?, token: page.token, before: page.before,
                  people: page.recipients, answers: page.entry.director? || (page.entry.team? && page.routing.lead.present? && page.routing.device_id.present?),
                  messages: page.messages.map { |message| said(message, page) } })
    end

    def say
      files = attached
      return invalid unless files

      result = Rooms::Post.call(**owner, channel: @input["channel"] || "director", body: @input["body"], token: @input["token"], files:, count: files.size)
      result.ok? ? Result.ok({ id: result.value.id }) : result
    ensure
      files&.each { |file| file.tempfile.close! }
    end

    # The files arrive inside the message. Their name keeps them out of the logs, and the chat checks them like any upload.
    def attached
      rows = @input.fetch("input_files", [])
      return unless rows.is_a?(Array) && rows.size <= Rooms::Uploads::COUNT
      return unless rows.all? { |row| row.is_a?(Hash) && row.keys.sort == %w[data name] && row.values.all?(String) }

      rows.map { |row| [ row["name"], row["data"].unpack1("m0") ] }.map do |name, bytes|
        tempfile = Tempfile.new("coworkers", binmode: true)
        tempfile.write(bytes)
        tempfile.rewind
        ActionDispatch::Http::UploadedFile.new(tempfile:, filename: name)
      end
    rescue ArgumentError
      nil
    end

    def decide
      return invalid unless %w[approve decline].include?(@input["decision"])

      result = Goals::Decide.call(**owner, goal_id: @input["goal_id"], approve: @input["decision"] == "approve")
      result.ok? ? Result.ok({ status: result.value.status }) : result
    end

    def settle
      result = Goals::Answer.call(**owner, task_id: @input["task_id"], decision: @input["decision"], note: @input["note"])
      result.ok? ? Result.ok({ status: result.value.status }) : result
    end

    def task(row)
      scope = "member.coworker_overview"
      { id: row.task.id, ticket: row.task.ticket&.code, title: row.task.title, goal: row.task.goal.title, team: row.task.team.name,
        state: row.state, label: I18n.t("#{scope}.badges.#{row.state}"), reason: I18n.t("#{scope}.reasons.#{row.reason}", **row.details),
        who: row.who && (row.name || I18n.t("#{scope}.who.#{row.who}")), since: row.since.utc.iso8601,
        look: row.task.puck_id && Office::Crew.look(row.task.puck_id) }
    end

    def proposed
      Goal.where(**owner, status: "proposed").preload(tasks: %i[team project]).order(:created_at, :id).map do |goal|
        { id: goal.id, title: goal.title, outcome: goal.outcome, teams: goal.tasks.map { |task| task.team.name }.uniq, tasks: goal.tasks.map do |task|
          { title: task.title, outcome: task.outcome,
            where: I18n.t("member.coworker_goals.where", team: task.team.name, project: task.project.key, folder: task.folder) }
        end }
      end
    end

    # Only what nobody else could move.
    def questions(board)
      board.rows.map(&:task).select { |task| task.goal.approved? && task.waits_for == "owner" && %w[blocked delivered].include?(task.status) }.map do |task|
        note = task.attempts.last&.note
        { id: task.id, ticket: task.ticket&.code, title: task.title, outcome: task.outcome, status: task.status,
          note: note.present? ? Member::BaseController.helpers.coworker_note(note) : nil }
      end
    end

    def said(message, page)
      turn = page.turns[message.id]
      name = turn&.puck&.name || I18n.t("member.coworker_chat.director")
      { id: message.id, body: message.body.to_s, at: message.created_at.utc.iso8601, reply: turn&.reply, author: message.author&.name,
        by: (name if turn), look: (turn.puck_id ? Office::Crew.look(turn.puck_id) : Office::Crew::DIRECTOR_LOOK if turn), files: message.room_files.map(&:filename),
        waiting: turn && turn.status != "answered" ? I18n.t("#{TURN}.#{turn.status}", name:) : nil,
        changes: page.changes.fetch(message.id, []).filter_map { |change| changed(change, page.names) } }
    end

    def changed(change, names)
      return I18n.t("#{TURN}.refusals.#{change.refusal}") if change.status == "refused"
      return I18n.t("#{TURN}.removed") if change.status == "undone"
      return I18n.t("#{TURN}.#{change.action}") if change.task_id
      return if change.goal_id
      return I18n.t("#{TURN}.opened", team: names.fetch(change.team_id, I18n.t("#{TURN}.former_team"))) if change.action == "open_team"

      I18n.t("#{TURN}.#{change.action}", name: names.fetch(change.puck_id, I18n.t("#{TURN}.former_role")))
    end

    def invalid = Result.err(AppError.new("Invalid request", code: "R422-COWORKERS-066"))
    def unavailable = Result.err(AppError.new("Mac unavailable", code: "R409-COWORKERS-066", status: :conflict))
  end
end
