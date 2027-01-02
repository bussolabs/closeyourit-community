# frozen_string_literal: true

module Coworkers
  # What the Mac app shows and lets its owner decide: the same facts, words and rules as the web pages.
  # The caller locks the device and the API session.
  class MacPanel < ApplicationService
    KEYS = { overview: [], room: %w[channel], say: %w[body token], decide: %w[decision goal_id], settle: %w[decision note task_id] }.freeze
    # Without a channel a message goes to the director, as the first version of the app expects.
    OPTIONAL = { room: %w[before], say: %w[channel input_files mention] }.freeze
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

    # Who is not in a team does not answer: that message is only kept.
    def room
      history = Rooms::History.call(**owner, channel: @input["channel"], before: @input["before"])
      return history if history.err?

      page = history.value
      Result.ok({ channel: page.entry.channel, title: page.entry.title, team: page.entry.team_name, favorite: page.entry.favorite?, token: page.token, before: page.before,
                  people: page.recipients, answers: page.entry.director? || (page.routing.lead.present? && page.routing.device_id.present?), mentions: mentions(page),
                  messages: conversation(page) })
    end

    # The director also tells what nobody asked in a chat: the plans of the leads, and how every goal ended.
    def conversation(page)
      rows = page.messages.map { |message| [ message.created_at, said(message, page) ] }
      rows += unasked(page) if page.entry.director?
      rows.sort_by.with_index { |(at, _), index| [ at, index ] }.map(&:last)
    end

    # Each page of the chat carries only what happened while its messages were written.
    def unasked(page)
      from = page.messages.first.created_at if page.before
      to = Chat::Message.where(id: @input["before"]).pick(:created_at) if @input["before"]
      goals = Goal.where(**owner).preload(tasks: %i[team project]).limit(ROWS)
      plans = goals.where(message_id: nil, created_at: from...to).order(created_at: :desc).to_a
      closed = goals.where(status: %w[completed stopped], updated_at: from...to).order(updated_at: :desc).to_a
      leads = Puck.where(id: plans.filter_map { |goal| goal.tasks.first&.author_puck_id }, organization: @device.organization).index_by(&:id)
      plans.map { |goal| [ goal.created_at, offered(goal, leads[goal.tasks.first&.author_puck_id]) ] } +
        closed.map { |goal| [ goal.updated_at, ended(goal) ] }
    end

    def offered(goal, lead)
      written("proposed-#{goal.id}", goal.created_at, I18n.t("member.coworker_goals.unasked.proposed"), lead:, goals: [ shown(goal) ])
    end

    # A divided task speaks for its parts, except for a part dropped while the rest was done.
    def ended(goal)
      done, dropped = goal.tasks.partition { |task| task.status == "done" }
      gone = dropped.map(&:id)
      done = done.reject(&:parent_id)
      dropped = dropped.reject { |task| gone.include?(task.parent_id) }
      lines = [ I18n.t("member.coworker_goals.unasked.#{goal.status}", title: goal.title), *done.map { |task| "- #{task.title}" } ]
      lines.push(I18n.t("member.coworker_goals.unasked.dropped"), *dropped.map { |task| "- #{task.title}" }) if dropped.any?
      written("ended-#{goal.id}", goal.updated_at, lines.join("\n"))
    end

    def written(id, at, reply, lead: nil, goals: [])
      { id:, body: "", at: at.utc.iso8601, author: nil, files: [], unasked: true, reply:, waiting: nil, changes: [], goals:, passed: nil,
        by: lead&.name || I18n.t("member.coworker_chat.director"), look: lead ? Office::Crew.look(lead.id) : Office::Crew::DIRECTOR_LOOK }
    end

    # Who can be asked by name in the room of a team. Without a name the lead answers.
    def mentions(page)
      return [] unless page.entry.team? && page.routing.device_id

      page.routing.choices.map { |choice| { name: choice.name, token: choice.token, look: Office::Crew.look(choice.id) } }
    end

    def say
      files = attached
      return invalid unless files

      result = Rooms::Post.call(**owner, channel: @input["channel"] || "director", body: @input["body"], token: @input["token"],
                                 mention: @input["mention"], files:, count: files.size)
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
      Goal.where(**owner, status: "proposed").preload(tasks: %i[team project]).order(:created_at, :id).map { |goal| plan(goal) }
    end

    def plan(goal)
      { id: goal.id, title: goal.title, outcome: goal.outcome, teams: goal.tasks.map { |task| task.team.name }.uniq, tasks: goal.tasks.map do |task|
        { title: task.title, outcome: task.outcome,
          where: I18n.t("member.coworker_goals.where", team: task.team.name, project: task.project.key, folder: task.folder) }
      end }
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
      passed = page.passed[message.id]
      { id: message.id, body: message.body.to_s, at: message.created_at.utc.iso8601, author: message.author&.name, files: message.room_files.map(&:filename),
        **answered(page.turns[message.id], page.changes.fetch(message.id, []), page),
        passed: passed && answered(passed, page.changes.fetch(passed.id, []), page) }
    end

    def answered(turn, changes, page)
      name = turn&.puck&.name || I18n.t("member.coworker_chat.director")
      { reply: turn&.reply, by: (name if turn), look: (turn.puck_id ? Office::Crew.look(turn.puck_id) : Office::Crew::DIRECTOR_LOOK if turn),
        waiting: turn && turn.status != "answered" ? I18n.t("#{TURN}.#{turn.status}", name:) : nil,
        changes: changes.filter_map { |change| changed(change, page.names) }, goals: planned(changes, page) }
    end

    # The plan is decided where it was asked for, and then says what became of it.
    def planned(changes, page)
      changes.reject(&:task_id).filter_map { |change| page.goals[change.goal_id] }.map { |goal| shown(goal) }
    end

    def shown(goal) = plan(goal).merge(status: goal.status, label: I18n.t("member.coworker_goals.states.#{goal.status}"))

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
