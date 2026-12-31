# frozen_string_literal: true

module Coworkers
  # The pages of the Mac app around the chat: teams, tickets, memory and the daily meeting. Every operation goes through
  # the service the site uses, so the app never has a rule of its own. The caller locks the device and the API session.
  class MacPages < ApplicationService
    KEYS = { workspace: [ [], [] ], tickets: [ [], [] ], favorite: [ %w[channel selected token], [] ],
             memory: [ %w[team_id], %w[project_id] ], remember: [ %w[team_id title body token], %w[project_id] ],
             review: [ %w[team_id id command version token], %w[project_id] ], forget: [ %w[team_id id], [] ],
             meeting: [ [], [] ], schedule: [ %w[hour minute on], [] ],
             organize: [ %w[command], %w[team_id version name instructions project_id project_ids puck_id supervisor_id] ] }.freeze
    COMMANDS = { "create" => %i[name], "link" => %i[project_id], "unlink" => %i[project_id], "add_role" => %i[name instructions project_ids],
                 "report_to" => %i[puck_id supervisor_id], "disable" => %i[puck_id], "enable" => %i[puck_id] }.freeze
    TICKETS = 200
    MEETINGS = 14
    WORDS = "member.coworker_overview"

    def initialize(device:, operation:, input:)
      @device = device
      @operation = operation
      @input = input
    end

    def call
      return failure("unavailable", "R409-COWORKERS-067", :conflict) unless Coworkers.macs? && @device.purpose == "mac" && !@device.revoked_at?

      required, optional = KEYS.fetch(@operation)
      return invalid unless (required - @input.keys).empty? && (@input.keys - required - optional).empty?

      I18n.with_locale(@device.account.effective_locale) { send(@operation) }
    end

    private

    def owner = { account: @device.account, organization: @device.organization }
    def visible = @visible ||= Authorization::VisibleScope.new(**owner)
    def manager? = Authorization::Resolver.new(**owner).can?("organization.manage")

    # ---- teams ----

    def workspace
      entries = Rooms::Directory.new(**owner).entries
      return failure("unavailable", "R404-COWORKERS-067", :not_found) if entries.empty?

      people = Office::Crew.new(entries:, **owner).people.index_by(&:channel)
      projects = visible.projects.order(:key).to_a
      Result.ok({ organization: @device.organization.name, manager: manager?, director: person(people.fetch("director")),
                  teams: teams(entries, people, projects), available: manager? ? projects.map { |project| label(project) } : [],
                  personal: entries.select { |entry| entry.kind == "puck" && entry.team_id.nil? }.map { |entry| { channel: entry.channel, name: entry.title, favorite: entry.favorite? } } })
    end

    def teams(entries, people, projects)
      rooms = entries.select(&:team?)
      versions = Team.where(id: rooms.map(&:team_id)).pluck(:id, :hierarchy_version).to_h
      links = Connections::CoworkerProject.where(team_id: versions.keys).pluck(:team_id, :project_id).group_by(&:first).transform_values { |rows| rows.map(&:last) }
      live = visible.tickets.joins(:status).merge(Types::TicketStatus.where.not(category: :done)).where(project_id: links.values.flatten).group(:project_id)
      counts = { open: live, progress: live.merge(Types::TicketStatus.category_in_progress.where(review_gate: false)),
                 review: live.merge(Types::TicketStatus.review_gates) }.transform_values(&:count)
      above = Connections::PuckSupervisor.where(puck_id: entries.filter_map(&:puck_id)).pluck(:puck_id, :supervisor_id).to_h
      rooms.map do |room|
        own = projects.select { |project| links.fetch(room.team_id, []).include?(project.id) }
        { id: room.team_id, channel: room.channel, name: room.title, favorite: room.favorite?, version: versions[room.team_id],
          projects: own.map { |project| label(project).merge(counts.transform_values { |found| found.fetch(project.id, 0) }) },
          people: entries.select { |entry| entry.puck_id && entry.team_id == room.team_id }.map do |entry|
            person(people.fetch(entry.channel)).merge(supervisor_id: above[entry.puck_id], favorite: entry.favorite?, projects: entry.project_ids)
          end }
      end
    end

    def label(project) = { id: project.id, key: project.key, name: project.name }

    def person(who)
      { id: who.id, name: who.name, channel: who.channel, look: who.look, state: who.state, label: I18n.t("member.coworkers.office_crew.#{who.state}"),
        task: who.task, last_at: who.last_at&.utc&.iso8601 }
    end

    def organize
      fields = COMMANDS[@input["command"]]
      return invalid unless fields && @input.except("project_ids", "version").values.all?(String)

      values = fields.index_with { |field| @input[field.to_s] }.compact
      # The page gives a project to the whole team, like the site.
      values[:share] = @input["command"] == "link" if values.key?(:project_id)
      result = nil
      ApplicationRecord.transaction(requires_new: true) do
        result = manage(@input["command"].to_sym, @input["version"], **values)
        result = placed(result.value) if result.ok? && @input["command"] == "add_role" && @input["supervisor_id"].present?
        raise ActiveRecord::Rollback if result.err?
      end
      result.ok? ? Result.ok({ id: result.value.try(:id) }) : result
    end

    def manage(action, version, **values) = Teams::Manage.call(**owner, action:, team_id: @input["team_id"], expected_version: version, **values)

    # A new role that reports to nobody would look like a second lead.
    def placed(puck)
      manage(:report_to, Team.find(@input["team_id"]).hierarchy_version, puck_id: puck.id, supervisor_id: @input["supervisor_id"])
    end

    def favorite
      result = Rooms::Favorite.call(**owner, **@input.symbolize_keys)
      result.ok? ? Result.ok({ selected: @input["selected"] }) : result
    end

    # ---- tickets ----

    # Open work first, then the latest closed one.
    def tickets
      links = Connections::CoworkerProject.joins(:team).where(coworkers_teams: { id: team_ids }).pluck(:project_id, :team_id)
      rows = visible.tickets.joins(:status).where(project_id: links.map(&:first)).preload(:status, :project)
      sorted = rows.order(Arel.sql("types_ticket_statuses.category = 2"), updated_at: :desc, id: :asc).limit(TICKETS + 1).to_a
      Result.ok({ tickets: sorted.first(TICKETS).map { |ticket| row(ticket, links) }, more: sorted.size > TICKETS })
    end

    def team_ids = Rooms::Directory.new(**owner).entries.select(&:team?).map(&:team_id)

    def row(ticket, links)
      { code: ticket.code, title: ticket.title, project: ticket.project.key, teams: links.filter_map { |project, team| team if project == ticket.project_id },
        category: ticket.status.category, status: ticket.status.display_label, review: ticket.status.review_gate?, updated_at: ticket.updated_at.utc.iso8601,
        path: Rails.application.routes.url_helpers.member_ticket_path(ticket) }
    end

    # ---- memory ----

    def team = { team_id: @input["team_id"], project_id: @input["project_id"].presence }

    # Colleagues propose rules for one project, so without a project the page holds those of the team and of each project.
    def memory
      pages = %w[current pending own].map { |view| Knowledge::Browse.call(**owner, **team, view:) }
      pages += pages.first.value.projects.keys.flat_map { |id| browse_project(id) } if pages.all?(&:ok?) && team[:project_id].nil?
      wrong = pages.find(&:err?)
      return wrong if wrong

      pages = pages.map(&:value)
      own = pages.find { |page| page.view == "own" }
      rules, pending = %w[current pending].map { |view| pages.select { |page| page.view == view } }
      Result.ok({ manager: own.manager, token: rules.first.token, more: pages.any?(&:more), rules: told_rules(rules), pending: told_rules(pending),
                  notes: own.notes.map { |note| { id: note.id, body: note.body, who: note.puck.name, from: note.task_attempt.task.title, at: note.created_at.utc.iso8601 } } })
    end

    def browse_project(id) = %w[current pending].map { |view| Knowledge::Browse.call(**owner, team_id: team[:team_id], project_id: id, view:) }

    # Newest first. Every rule carries the receipt of its own project.
    def told_rules(pages)
      pages.flat_map { |page| page.entries.map { |item| [ item, page ] } }.sort_by { |item, _| item.created_at }.reverse.map do |item, page|
        rule(item).merge(project_id: page.project_id, project: page.projects[page.project_id], token: page.token)
      end
    end

    def rule(item)
      { id: item.id, title: item.title, body: item.body, source: item.source, version: item.version, author: item.author_name,
        reviewer: item.reviewer_name, external: item.external, at: item.created_at.utc.iso8601 }
    end

    def remember
      settle(Knowledge::Suggest.call(**owner, **team, token: @input["token"], title: @input["title"], body: @input["body"], source: I18n.t("member.coworkers.mac.source")))
    end

    def review
      settle(Knowledge::Decide.call(**owner, **team, token: @input["token"], id: @input["id"], command: @input["command"], confirmed: true, version: @input["version"]))
    end

    def forget = settle(Knowledge::Forget.call(**owner, **team, id: @input["id"]))
    def settle(result) = result.ok? ? Result.ok({ id: result.value.id, status: result.value.status }) : result

    # ---- meeting ----

    def plan
      @plan ||= MeetingPlan.find_or_initialize_by(**owner) { |new| new.assign_attributes(hour: 9, minute: 0, time_zone: "Europe/Rome", paused: true) }
    end

    def meeting
      saved = plan.persisted? ? plan.meetings.limit(MEETINGS).to_a : []
      ids = saved.flat_map { |item| item.lines.pluck("task") }.uniq
      # The lines hold identifiers: only tasks the person can still open get a title.
      tasks = Task.where(id: ids, account_id: @device.account_id, project_id: visible.projects.select(:id)).preload(:team, :goal, ticket: :project).index_by(&:id)
      Result.ok({ on: plan.persisted? && !plan.paused?, hour: plan.hour, minute: plan.minute, time_zone: plan.time_zone, next: (plan.next_run_at unless plan.paused?)&.utc&.iso8601,
                  meetings: saved.map { |item| summary(item, tasks) } })
    end

    def summary(item, tasks)
      { id: item.id, at: item.scheduled_at.utc.iso8601, from: item.covers_from.utc.iso8601, to: item.covers_to.utc.iso8601,
        lines: item.lines.filter_map { |line| told(line, tasks[line["task"]]) } }
    end

    def told(line, task)
      return unless task

      { title: task.title, ticket: task.ticket&.code, team: task.team.name, goal: task.goal.title, state: line["state"], label: I18n.t("#{WORDS}.badges.#{line['state']}"),
        reason: I18n.t("#{WORDS}.reasons.#{line['reason']}", **line["details"].symbolize_keys), owner: line["who"] == "owner",
        who: line["who"] && (line["name"] || I18n.t("#{WORDS}.who.#{line['who']}")), look: task.puck_id && Office::Crew.look(task.puck_id) }
    end

    def schedule
      return invalid unless @input.values_at("hour", "minute").all?(Integer) && [ true, false ].include?(@input["on"])

      plan.update(hour: @input["hour"], minute: @input["minute"], paused: !@input["on"]) ? Result.ok({ on: @input["on"] }) : invalid
    end

    def invalid = failure("invalid", "R422-COWORKERS-067", :unprocessable_content)
    def failure(reason, code, status) = Result.err(AppError.new("Request #{reason}", code:, status:))
  end
end
