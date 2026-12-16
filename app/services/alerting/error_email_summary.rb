# frozen_string_literal: true

module Alerting
  # The summary keeps only a count, recomputed at preparation and again at email delivery. CYRA-1250
  class ErrorEmailSummary
    def self.summary?(notification) = notification.subject_type == "Alerting::ErrorEmailWindow"

    def self.refresh(notification, digest: false)
      return true unless summary?(notification)
      return false if notification.reload.status_sent?

      window = ErrorEmailWindow.find_by(id: notification.subject_id)
      return skip(notification) unless window

      new(window).refresh(notification, digest: digest)
    end

    def self.skip(notification)
      notification.update!(status: :skipped, delivery_started_at: nil, delivery_job_id: nil)
      false
    end

    def initialize(window)
      @window = window
      @rule = window.rule
      @account = window.account
      @preference = Preference.for(account: @account, organization: @rule.organization)
    end

    def prepare
      count = allowed_count
      return if count.zero?

      ::Notifications::Deliver.email(payload: payload(count), quiet: @preference.quiet_now?, bucket: decision[:bucket])
    end

    def refresh(notification, digest:)
      count = allowed_count
      return self.class.skip(notification) if count.zero?

      notification.update!(title: title(count), body: nil)
      if @preference.quiet_now?
        notification.update!(status: :held, digest_bucket: decision[:bucket], delivery_started_at: nil, delivery_job_id: nil)
        return false
      end
      if decision[:bucket] && (!digest || notification.digest_bucket != decision[:bucket].to_s)
        notification.update!(status: :queued, digest_bucket: decision[:bucket], delivery_started_at: nil, delivery_job_id: nil)
        return false
      end
      true
    end

    private

    def decision
      @decision ||= @preference.channels_for("error_new", connected_telegram: @account.connected_telegram?)[:email]
    end

    def allowed_count
      return 0 unless @rule.enabled? && !@rule.muted? && @rule.event_error_new? && !@rule.unhandled_only?
      return 0 unless @preference.source_enabled?("error_new") && decision[:deliver] && @account.human?

      groups = Errors::Group.where(id: @window.entries.where(immediate: false).select(:group_id))
      groups = groups.where(project_id: @rule.project_id) if @rule.project_id
      minimum = [ @preference.min_level, @rule.min_level ].compact.max
      groups = groups.where("level >= ?", minimum) if minimum
      if @rule.environment_id
        groups = groups.where(id: Errors::Event.where(environment: @rule.environment.code).select(:group_id))
      end
      projects = Projects::Project.where(id: groups.select(:project_id), organization_id: @rule.organization_id)
      visible_ids = projects.select { |project| Recipients.for(project: project).exists?(id: @account.id) }.map(&:id)
      groups.where(project_id: visible_ids).count
    end

    def title(count)
      I18n.t("alerting.alerts.mailer.error_summary.title", count: count, locale: @account.effective_locale)
    end

    def payload(count)
      ::Notifications::Payload.new(
        organization: @rule.organization, account: @account, rule: @rule, subject: @window,
        event_type: "error_new", title: title(count), body: nil,
        url: ::Notifications::Link.error_summary_path,
        dedup_key: "error-summary:#{@window.id}", mailer: AlertsMailer.method(:error_summary)
      )
    end
  end
end
