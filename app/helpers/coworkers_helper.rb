module CoworkersHelper
  def local_coworker_favorites = local_coworker_entries.select(&:favorite?)

  def local_coworker_entries
    return [] unless Rails.env.local? && !Coworkers.remote? && request.local? && %w[127.0.0.1 localhost [::1]].include?(request.host)
    return [] unless Current.true_account == Current.account && Current.account&.human?

    @coworker_chat_directory ||= Coworkers::Rooms::Directory.new(account: Current.account, organization: Current.organization)
    @coworker_chat_directory.entries
  end

  # What happened to an action a Puck proposed, as the key of its one-line outcome (CYRA-1017).
  def coworker_action_outcome(proposal)
    return proposal.status if proposal.status_pending? || proposal.status_running? || proposal.status_uncertain?
    return "failed" if proposal.status_failed?

    origin = proposal.origin == "rule" || proposal.error_code == "R403-COWORKERS-002" ? "rule" : "user"
    "#{proposal.status_confirmed? ? 'confirmed' : 'discarded'}_#{origin}"
  end

  # "Every weekday at 08:00 · next: 7 Oct 08:00 (Europe/Rome)" (CYRA-1001).
  def coworker_schedule_summary(schedule)
    when_text = t("member.coworkers.schedules.every.#{schedule.frequency}", time: format("%02d:%02d", schedule.hour, schedule.minute),
                  minute: format("%02d", schedule.minute), day: t("date.day_names")[schedule.weekday.to_i])
    return "#{when_text} · #{t('member.coworkers.schedules.paused')}" if schedule.paused?

    "#{when_text} · #{t('member.coworkers.schedules.next', at: l(schedule.next_run_at.in_time_zone(schedule.time_zone), format: '%-d %b %H:%M'))} (#{schedule.time_zone})"
  end

  # The owner's quiet-hours zone when set, otherwise the application's.
  def coworker_default_time_zone
    Alerting::Preference.for(account: Current.account, organization: Current.organization).quiet_hours_tz.presence || Time.zone.tzinfo.name
  end

  # The same places hold shared entries or, in the "own" view, what each colleague learned there.
  def knowledge_place(page, key = nil)
    scope = "member.coworker_knowledge"
    return key ? t("#{scope}.project", key:) : t("#{scope}.rules") unless page.view == "own"

    key ? t("#{scope}.learned_on", key:) : t("#{scope}.learned")
  end
end
