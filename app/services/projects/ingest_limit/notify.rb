# frozen_string_literal: true

module Projects
  module IngestLimit
    # Tells the owners and admins of the organization that a project went over its daily data limit
    # (CYRA-1249). Direct dispatch, rule nil; one notice per project, day, account and channel.
    class Notify < ApplicationService
      def initialize(project:, day:)
        @project = project
        @day = day
      end

      def call
        delivered = recipients.sum { |account| deliver_to(account) }
        Result.ok(delivered)
      end

      private

      def organization = @project.organization

      def recipients
        ids = Connections::Membership.where(organization_id: organization.id, role: %i[owner admin]).select(:account_id)
        Accounts::Account.human.where(id: ids)
      end

      def deliver_to(account)
        pref = Alerting::Preference.for(account:, organization:)
        channels = pref.channels_for(:ingest_limit_reached, connected_telegram: account.connected_telegram?)

        count = ok(::Notifications::Deliver.in_app(payload: payload(account, "in_app")))
        telegram = deliver_telegram(account, channels[:telegram])
        count += ok(telegram)
        return count if ::Notifications::Deliver.reached_by_telegram?(telegram) || !channels[:email][:deliver]

        count + ok(::Notifications::Deliver.email(
          payload: payload(account, "email", mailer: Alerting::AlertsMailer.method(:triggered)),
          quiet: pref.quiet_now?, bucket: channels[:email][:bucket]
        ))
      end

      def deliver_telegram(account, decision)
        return unless decision[:deliver]

        ::Notifications::Deliver.telegram(payload: payload(account, "telegram"), bucket: decision[:bucket])
      end

      def ok(result) = result&.ok? ? 1 : 0

      def payload(account, via, mailer: nil)
        ::Notifications::Payload.new(
          organization:, project: @project, account:, subject: @project, event_type: :ingest_limit_reached,
          title: I18n.t("projects.ingest_limit.notice.title", project: @project.name),
          body: I18n.t("projects.ingest_limit.notice.body", limit: Ingest::DailyVolume.limit_bytes(@project) / 1.megabyte),
          url: Rails.application.routes.url_helpers.member_project_settings_path(@project, section: "ingest"),
          dedup_key: "ingest_limit:#{@project.id}:#{@day.iso8601}:#{account.id}:#{via}", mailer:
        )
      end
    end
  end
end
