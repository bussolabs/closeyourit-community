# frozen_string_literal: true

module Agents
  module Workflows
    # CYRA-1196 — the 30 minutes after a release proved in production, watched for new errors. The watch
    # opens when the probe confirms the release (Probes::Observe) and closes when the window ends or after
    # its one alert. New means open, with its first production event inside the window and none before:
    # the version label the apps send is not needed. The alert goes through the rules (release_error_new).
    class ReleaseWatch < ApplicationService
      WINDOW = 30.minutes
      EVENT_TYPE = "release_error_new"
      ACTION = "release_watch_error_found"
      PRODUCTION = Projects::Release::DEFAULT_ENVIRONMENT
      BATCH = 100

      # The columns that open a watch, written together with the release proof.
      def self.open_attributes(now) = { release_watch_ends_at: now + WINDOW, release_watch_alerted_at: nil, release_watch_closed_at: nil }

      # The released version, from the probe that proved the release.
      def self.version_for(workflow)
        workflow.probes.where(kind: "deploy_smoke").where.not(closed_at: nil).order(closed_at: :desc).first&.expected_version
      end

      def initialize(now: Time.current)
        @now = now
      end

      def call
        alerted = 0
        Agents::Workflow.release_watch_open.includes(ticket: :project).order(:release_watch_ends_at).limit(BATCH).each do |workflow|
          alerted += 1 if watch(workflow)
        rescue StandardError => e
          Rails.logger.error("Agents::Workflows::ReleaseWatch: #{workflow.id} #{e.class}: #{e.message}")
        end
        Result.ok(alerted)
      end

      private

      def watch(workflow)
        error = first_new_error(workflow)
        return alert!(workflow, error) if error

        close!(workflow) if workflow.release_watch_ends_at <= @now
        false
      end

      # Open groups of the project with a production event in the window and none before it; the one
      # whose first production event came first.
      def first_new_error(workflow)
        starts_at = workflow.release_watch_ends_at - WINDOW
        groups = Errors::Group.arel_table
        production = Errors::Event.where(Errors::Event.arel_table[:group_id].eq(groups[:id])).where(environment: PRODUCTION)
        first_event = production.select(Errors::Event.arel_table[:occurred_at].minimum)
        Errors::Group.status_unresolved
                     .where(project_id: workflow.ticket.project_id)
                     .where(production.where(occurred_at: starts_at..workflow.release_watch_ends_at).arel.exists)
                     .where.not(production.where(occurred_at: ...starts_at).arel.exists)
                     .order(Arel.sql("(#{first_event.to_sql}) ASC"), :id)
                     .first
      end

      # The mark, the ticket history row and the alert request in one step: a watch alerts once.
      def alert!(workflow, error)
        version = self.class.version_for(workflow)
        ActiveRecord::Base.transaction do
          marked = Agents::Workflow.where(id: workflow.id, release_watch_alerted_at: nil, release_watch_closed_at: nil)
                                   .update_all(release_watch_alerted_at: @now, release_watch_closed_at: @now, updated_at: @now)
          next false if marked.zero?

          record!(workflow, error, version)
          Alerting::EvaluateJob.perform_later(
            event_type: EVENT_TYPE, subject_type: workflow.class.name, subject_id: workflow.id,
            project_id: workflow.ticket.project_id, environment: PRODUCTION,
            release: { "version" => version, "error_group_id" => error.id }
          )
          true
        end
      end

      def close!(workflow)
        Agents::Workflow.where(id: workflow.id, release_watch_closed_at: nil)
                        .update_all(release_watch_closed_at: @now, updated_at: @now)
      end

      # No actor, a system name: a program wrote this row, not a person (CYRA-406).
      def record!(workflow, error, version)
        Ticketing::RecordActivity.call(
          ticket: workflow.ticket, action: ACTION, actor_name: I18n.t("member.tickets.activity.system.autopilot"),
          data: { version:, error_group_id: error.id, error: error.title }
        )
      end
    end
  end
end
