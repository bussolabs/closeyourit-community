module Coworkers
  # Unattended checks of a Puck's projects (CYRA-1011). Rails finds the new signals itself; the model
  # runs only when there is something new, and its proposals always wait for a person.
  module Watch
    Signal = Data.define(:key, :text)
    MAX_REPORTED = 500
    MAX_SIGNALS = 10
    MAX_ATTEMPTS = 3

    # Oldest first and without what was already reported, one signal more than a check takes: that one
    # says a burst goes on, so the window stays where it is and nothing beyond the tenth is lost.
    def self.signals(puck, since:)
      project_ids = Scope.capture(account: puck.account, organization: puck.organization, puck: puck)["project_ids"]
      reported = puck.watch_state.fetch("reported", {}).keys
      (new_errors(project_ids, since, reported) + open_incidents(project_ids, since, reported)).first(MAX_SIGNALS + 1)
    end

    def self.new_errors(project_ids, since, reported)
      Errors::Group.status_unresolved.where(project_id: project_ids).where(first_seen_at: since..)
                   .where.not(id: reported_ids(reported, "error_group"))
                   .includes(:project).order(:first_seen_at, :id).limit(MAX_SIGNALS + 1)
                   .map { |group| Signal.new(key: "error_group:#{group.id}", text: "#{group.project.key}: new error \"#{group.title}\"") }
    end

    def self.open_incidents(project_ids, since, reported)
      Uptime::Incident.open.top_level.joins(:monitor).where(uptime_monitors: { project_id: project_ids })
                      .where(started_at: since..).where.not(id: reported_ids(reported, "uptime_incident"))
                      .includes(monitor: :project).order(:started_at, :id).limit(MAX_SIGNALS + 1)
                      .map { |incident| Signal.new(key: "uptime_incident:#{incident.id}", text: "#{incident.monitor.project.key}: monitor down since #{incident.started_at.utc.iso8601}") }
    end

    def self.reported_ids(keys, kind) = keys.filter_map { |key| key.delete_prefix("#{kind}:") if key.start_with?("#{kind}:") }

    # One check of one Puck: settle the previous run, start a watch run when there is news, then plan the next check.
    def self.check(puck, at: Time.current)
      return puck.update_columns(watch_next_at: at + 1.minute) unless settle(puck, at)

      since = Time.zone.parse(puck.watch_state["since"].to_s) || 1.day.ago
      pending = signals(puck, since: since)
      found = pending.first(MAX_SIGNALS)
      run = Start.call(puck: puck, kind: "watch", input: prompt(found)) if found.any?
      remember(puck, run, found, since, at, more: pending.size > MAX_SIGNALS)
    rescue Start::Busy, Start::OverBudget
      puck.update_columns(watch_next_at: at + 1.minute)
    end

    # A run ends in several places, one a bulk update without callbacks, so the next check settles it (CYRA-1289).
    # Completed or stopped by a person: its signals are reported. Failed, interrupted or past its deadline: they
    # come back with one more attempt, and the third gives them up unreported. Still working: false, wait a minute.
    def self.settle(puck, at)
      pending = puck.watch_state["pending"]
      return true if pending.blank?

      run = puck.runs.find_by(id: pending["run_id"])
      return false if run&.active? && !Limits.stale(Run.where(id: run.id)).exists?

      state = puck.watch_state.except("pending")
      reported = state.fetch("reported", {})
      if run&.status.in?(%w[completed stopped])
        state["reported"] = reported.merge(pending["keys"].index_with(pending["at"]))
        state["since"] = pending["at"] unless pending["more"]
      else
        attempts = state.fetch("attempts", {})
        attempts = attempts.merge(pending["keys"].to_h { |key| [ key, attempts.fetch(key, 0) + 1 ] })
        given_up = attempts.select { |_key, count| count >= MAX_ATTEMPTS }.keys
        state.merge!("reported" => reported.merge(given_up.index_with(at.utc.iso8601)), "attempts" => attempts)
      end
      store(puck, state)
      true
    end

    # since and reported stay where they are while the run works: settle moves them once it is over.
    def self.remember(puck, run, found, since, at, more:)
      state = puck.watch_state.slice("reported", "attempts")
      state.merge!(run ? { "since" => since.utc.iso8601, "pending" => { "run_id" => run.id, "keys" => found.map(&:key), "at" => at.utc.iso8601, "more" => more } }
                       : { "since" => at.utc.iso8601 })
      store(puck, state, watch_next_at: at + (more ? 1.minute : puck.watch_every_minutes.minutes))
    end

    # A signal's attempts end once it is reported or given up, and are trimmed with reported.
    def self.store(puck, state, **columns)
      reported = state.fetch("reported", {})
      attempts = state.fetch("attempts", {}).except(*reported.keys).to_a.last(MAX_REPORTED).to_h
      reported = reported.sort_by { |_key, time| time }.last(MAX_REPORTED).to_h
      # update_columns: the lock version guards memory edits, and a check must not invalidate them.
      puck.update_columns(watch_state: state.merge("reported" => reported, "attempts" => attempts), **columns)
    end

    def self.prompt(found)
      "Automatic check. New signals in your projects:\n" + found.map { |signal| "- #{signal.text} [#{signal.key}]" }.join("\n") +
        "\nStudy them with your tools, say what matters and propose the next step. Proposals wait for a person."
    end
    private_class_method :new_errors, :open_incidents, :reported_ids, :settle, :remember, :store, :prompt
  end
end
