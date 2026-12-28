# frozen_string_literal: true

module Servers
  module Nightly
    # One step of the night of an organization: judge the server at work, or start the next one.
    # The first problem stops the night, so the remaining servers are not touched. CYRA-1460
    class Advance < ApplicationService
      def initialize(organization:, now: Time.current)
        @organization = organization
        @now = now
      end

      def call
        run = Servers::NightlyRun.status_running.find_by(organization: @organization)
        run ? judge(run) : start_next
        Result.ok
      end

      private

      def judge(run)
        action = run.action
        return if action&.status_queued? || action&.status_running?
        return stop(run, "updates_failed") if action&.status_failed?
        return stop(run, "updates_unfinished") unless action&.status_succeeded?
        return if @now < action.finished_at + Servers::Constants::NIGHTLY_SETTLE_SECONDS.seconds

        reason, count = Health.call(host: run.host, reported_after: action.finished_at).value
        return stop(run, reason, count) if reason

        run.update!(status: :succeeded, finished_at: @now)
        Servers::Broadcast.refresh(run.host)
      end

      def start_next
        return unless Servers::Constants::NIGHTLY_HOURS.cover?(@now.hour)
        return if tonight.status_stopped.exists?

        host = next_host
        return if host.nil? || host.actions.active.exists?

        reason, count = Health.call(host:).value
        return stop(tonight.new(host:), reason, count) if reason

        start(host)
      end

      def tonight = Servers::NightlyRun.where(organization: @organization, night: @now.to_date)

      # A down server stays in the list: it is a problem to report. A paused one is set aside on purpose.
      def next_host
        Servers::Host.active.kept.where(organization: @organization, nightly_updates: true)
                     .where.not(status: :paused).where.not(id: tonight.select(:host_id))
                     .ordered.reject(&:database?).first
      end

      def start(host)
        ApplicationRecord.transaction do
          action = host.actions.create!(organization: @organization, kind: "apply_security_updates",
                                        idempotency_key: "nightly:#{@now.to_date}", expires_at: @now + 1.hour)
          tonight.create!(host:, action:)
        end
        Servers::Broadcast.refresh(host)
      end

      def stop(run, reason, count = 0)
        run.update!(status: :stopped, reason:, reason_count: count, finished_at: @now)
        Alerting::EvaluateJob.perform_later(
          event_type: "server_nightly_updates_stopped", subject_type: "Servers::Host", subject_id: run.host_id,
          project_id: nil, organization_id: run.organization_id,
          episode_ms: Alerting::EvaluateJob.episode_ms(@now)
        )
        Servers::Broadcast.refresh(run.host)
      end
    end
  end
end
