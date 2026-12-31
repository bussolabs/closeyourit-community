module CoworkersHelper
  def local_coworker_favorites = local_coworker_entries.select(&:favorite?)

  def local_coworker_entries
    return [] unless Rails.env.local? && !Coworkers.remote? && request.local? && %w[127.0.0.1 localhost [::1]].include?(request.host)
    return [] unless Current.true_account == Current.account && Current.account&.human?

    @coworker_chat_directory ||= Coworkers::Rooms::Directory.new(account: Current.account, organization: Current.organization)
    @coworker_chat_directory.entries
  end

  USUAL_TEAMS = 6

  # The team whose chat, pages or memory are open.
  def open_coworker_team_id
    case controller_name
    when "coworker_teams" then params[:id]
    when "coworker_chat" then @entry.team_id if @entry&.team?
    when "coworker_knowledge" then params[:team_id]
    end
  end

  # The teams of the menu and the ones left behind "Show more", with the same choice as the Mac app (CYRA-1510):
  # favorites, then who is working, then the latest used. The open team is always there and the order never changes.
  def usual_coworker_teams
    teams = local_coworker_entries.select(&:team?)
    return [ teams, [] ] if teams.size <= USUAL_TEAMS

    crew = Coworkers::Office::Crew.new(entries: local_coworker_entries, account: Current.account, organization: Current.organization)
    team_ids = local_coworker_entries.to_h { |entry| [ entry.channel, entry.team_id ] }
    people = crew.people.group_by { |person| team_ids[person.channel] }
    kept = teams.each_with_index.min_by(USUAL_TEAMS) do |team, index|
      own = people.fetch(team.team_id, [])
      [ team.favorite? ? 0 : 1, own.any?(&:busy?) ? 0 : 1, -own.filter_map(&:last_at).max.to_f, index ]
    end
    kept = kept.map { |team, _| team.team_id }
    teams.partition { |team| kept.include?(team.team_id) || team.team_id == open_coworker_team_id }
  end

  # Goals and tasks that wait for the person; the menu counts them on every page of the local teams (CYRA-1510).
  def coworker_waiting
    @coworker_waiting ||= Coworkers::Goals::Waiting.new(account: Current.account, organization: Current.organization, projects: visible.projects)
  end

  def coworker_waiting_count = @coworker_waiting_count ||= coworker_waiting.count

  def coworker_team_tabs(team_id)
    { "chat" => member_coworker_chat_path(channel: "team-#{team_id}"), "agents" => member_coworker_team_path(team_id, tab: "agents"),
      "projects" => member_coworker_team_path(team_id, tab: "projects"), "work" => member_coworker_team_path(team_id, tab: "work"),
      "memory" => member_coworker_knowledge_path(team_id:) }
  end

  RECENT_RUNS = 50
  RECENT_ATTEMPTS = 20

  # The activity of a personal Puck: every past task with its result, and its latest chats and checks.
  def coworker_past_runs(puck)
    tasks = puck.runs.where(kind: "task").includes(:proposal_run, :action_proposals, { child_runs: :puck },
                                                   { screen_attachment: :blob }, { video_attachment: :blob })
    [ tasks.to_a, puck.runs.where.not(kind: "task").includes(:action_proposals).order(created_at: :desc).limit(RECENT_RUNS).to_a ]
  end

  # The activity of a colleague of a team: its latest tries at the viewer's own tasks, on projects they can open.
  def coworker_attempts(puck_id)
    tasks = Coworkers::Task.where(account_id: Current.account.id, organization_id: Current.organization.id, project_id: visible.projects.select(:id))
    Coworkers::TaskAttempt.where(puck_id:, task_id: tasks.select(:id)).preload(task: { ticket: :project })
                          .order(created_at: :desc, id: :desc).limit(RECENT_ATTEMPTS).to_a
  end

  # The rooms of the chat by kind: in each group the latest talk comes first, then the rooms without one (CYRA-1510).
  def coworker_rooms(entries, previews)
    recent = previews.keys.each_with_index.to_h
    order = entries.each_with_index.sort_by { |entry, index| [ recent.fetch(entry.identity, recent.size), index ] }.map(&:first)
    %w[director team puck].index_with { |kind| order.select { |entry| entry.kind == kind } }.compact_blank
  end

  def coworker_face(look, size: "size-9")
    image_tag "/coworkers/mascots/#{look}.webp", alt: "", width: 40, height: 40, class: "#{size} shrink-0 object-contain"
  end

  # What happened to an action a Puck proposed, as the key of its one-line outcome (CYRA-1017).
  def coworker_action_outcome(proposal)
    return proposal.status if proposal.status_pending? || proposal.status_running? || proposal.status_uncertain?
    return "failed" if proposal.status_failed?

    origin = proposal.origin == "rule" || proposal.error_code == "R403-COWORKERS-002" ? "rule" : "user"
    "#{proposal.status_confirmed? ? 'confirmed' : 'discarded'}_#{origin}"
  end

  # The same places hold shared entries or, in the "own" view, what each colleague learned there.
  def knowledge_place(page, key = nil)
    scope = "member.coworker_knowledge"
    return key ? t("#{scope}.project", key:) : t("#{scope}.rules") unless page.view == "own"

    key ? t("#{scope}.learned_on", key:) : t("#{scope}.learned")
  end
end
