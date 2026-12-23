# frozen_string_literal: true

module Agents
  module Workflows
    # The hold before production (CYRA-871): a release starts only once the wait after the staging check
    # is over, and never while a new, still open staging error appeared since. Resolving or ignoring
    # that error lifts the hold.
    #
    # The wait (CYRA-1000) is whole hours, picked on project, organization or platform: the closest
    # level wins, as for retention, else DEFAULT_HOURS. 0 skips the wait, never the error check. It is
    # read at check time and never stored, so a change applies at once to releases already waiting.
    #
    # Like ProductionLock, the predicate is SQL for the queue and Ruby for the claim, over one relation.
    #
    # CYRA-1221 — a run the supporter approved on a second-list topic carries `guarded_hold_hours`, written at the
    # approval: those hours add to the project's wait, also when the project's wait is 0.
    class ProductionHold
      DEFAULT_HOURS = 2
      HOURS_RANGE = 0..72
      # CYRA-1448 — two hours, the wait of a release that cannot be rolled back by itself. It was 24.
      GUARDED_EXTRA_HOURS = 2
      STAGING = "staging"
      PRODUCTION = "production"
      # CYRA-1424 — the reason while the trial release of a project with a staging channel is awaited.
      STAGING_DEPLOY = "staging_deploy"

      # The project's wait in hours: nil inherits, 0 is a choice. Callers rendering many rows pass the
      # organization and the platform settings already loaded.
      def self.hours(project, organization: project.organization, global: Settings::Global.instance)
        [ project.production_hold_hours, organization&.production_hold_hours ].compact.first || platform_hours(global)
      end

      # What a blank organization inherits: the platform's choice, else the system value.
      def self.platform_hours(global = Settings::Global.instance) = global.production_hold_hours || DEFAULT_HOURS

      def self.window(...) = hours(...).hours

      # CYRA-1424 — with a staging channel the wait counts from the trial release that went through, and
      # without one recorded production does not start, even at 0 hours. Other projects count from the merge.
      def self.deploy_gated?(project) = Github::Repository.with_staging_channel.exists?(project_id: project.id)

      # When the wait started, or nil while the trial release is awaited.
      def self.soak_start(workflow, gated:)
        gated ? workflow.closer_staging_deployed_at : workflow.closer_staging_verified_at
      end

      # The wait of one run: the project's window plus the hours its approval added (CYRA-1221).
      def self.run_window(workflow, window) = window + workflow.guarded_hold_hours.to_i.hours

      # True when the hold is released, for the outer agents_workflows + ticketing_tickets row.
      # `window` is the project's: the queue runs on one project at a time.
      # `approval_required` is the project's too: with it on, the go-ahead of a person is also needed (CYRA-1278).
      # `production_watch` is the project's as well: with it on, a new open error born in the live release holds
      # the next one (CYRA-1295).
      # `browser_proof` is the project's too: with it on, only a plan that declares a proof in a browser needs
      # that go-ahead (CYRA-1302).
      # `deploy_gated` is the project's too: the wait counts from the trial release (CYRA-1424).
      def self.released_sql(now:, window:, approval_required: false, production_watch: false, browser_proof: false,
                            deploy_gated: false)
        start = deploy_gated ? "agents_workflows.closer_staging_deployed_at" : "agents_workflows.closer_staging_verified_at"
        verified = if window.positive?
          ActiveRecord::Base.sanitize_sql_array([ "#{start} <= ?", now - window ])
        else
          "#{start} IS NOT NULL"
        end
        if deploy_gated
          verified = "agents_workflows.closer_staging_verified_at IS NOT NULL AND #{verified} AND #{history_checked_sql(window)}"
        end
        approved = if approval_required
          " AND agents_workflows.closer_production_approved_at IS NOT NULL"
        elsif browser_proof
          " AND (agents_workflows.closer_production_approved_at IS NOT NULL OR NOT #{BrowserProof.declared_sql})"
        else
          ""
        end
        watched = production_watch ? " AND NOT #{production_errors_sql}" : ""
        "#{verified} AND #{guarded_released_sql(now:, window:, start:)} AND NOT #{staging_errors_sql}#{approved}#{watched}"
      end

      # CYRA-1221 — the extra hours of a marked run, on the row itself: the twin of #run_window.
      def self.guarded_released_sql(now:, window:, start:)
        ActiveRecord::Base.sanitize_sql_array([
          "(agents_workflows.guarded_hold_hours IS NULL OR #{start} + " \
          "agents_workflows.guarded_hold_hours * INTERVAL '1 hour' <= ?)", now - window
        ])
      end
      private_class_method :guarded_released_sql

      # CYRA-1427 — with a staging channel the history of the trial releases must have been rebuilt in full after
      # the wait ended: a start that no check confirmed since (a check that did not run, GitHub unreadable) never
      # opens production.
      def self.history_checked_sql(window)
        "agents_workflows.closer_staging_last_error_code IS NULL AND agents_workflows.staging_history_checked_at >= " \
          "agents_workflows.closer_staging_deployed_at + make_interval(secs => #{window.to_i}, hours => COALESCE(agents_workflows.guarded_hold_hours, 0))"
      end

      # The Ruby side of history_checked_sql, for the claim.
      def self.history_checked?(workflow, wait_over_at)
        checked_at = workflow.staging_history_checked_at
        workflow.closer_staging_last_error_code.nil? && !checked_at.nil? && checked_at >= wait_over_at
      end

      # True when a new, still open error was born in the release now live in production (CYRA-1295).
      def self.production_errors_sql
        "EXISTS (#{live_release_errors(project: Ticketing::Ticket.arel_table[:project_id]).select(1).to_sql})"
      end

      # True when a new, still open staging error appeared after the staging check.
      def self.staging_errors_sql
        errors = new_staging_errors(project: Ticketing::Ticket.arel_table[:project_id],
                                    since: Agents::Workflow.arel_table[:closer_staging_verified_at])
        "EXISTS (#{errors.select(1).to_sql})"
      end

      # Why production waits, or nil when the hold is released.
      def self.reason(workflow, now:)
        verified_at = workflow.closer_staging_verified_at
        return if verified_at.nil?

        gated = deploy_gated?(workflow.ticket.project)
        started_at = soak_start(workflow, gated:)
        return { reason: STAGING_DEPLOY } if started_at.nil?

        wait = run_window(workflow, window(workflow.ticket.project))
        return { reason: "staging_soak", until: started_at + wait, **guarded_mark(workflow) } if soaking?(started_at, now:, window: wait)
        # CYRA-1427 — the wait is over, but no full check of staging confirmed it yet: the next one decides.
        return { reason: STAGING_DEPLOY } if gated && !history_checked?(workflow, started_at + wait)

        group_id = new_staging_errors(project: workflow.ticket.project_id, since: verified_at)
                   .order(:first_seen_at).pick(:id)
        return { reason: "staging_errors", error_group_id: group_id } if group_id

        live_error = live_release_error_id(workflow.ticket.project)
        return { reason: "production_errors", error_group_id: live_error } if live_error

        { reason: RequestProductionApproval::KIND } if RequestProductionApproval.pending?(workflow)
      end

      def self.live_release_error_id(project)
        return unless project.production_watch?

        live_release_errors(project: project.id).order(:first_seen_at).pick(:id)
      end
      private_class_method :live_release_error_id

      # A marked run says so with its soak, so whoever reads the wait knows why it is longer (CYRA-1221).
      def self.guarded_mark(workflow) = workflow.guarded_hold_hours.present? ? { guarded: true } : {}

      # With 0 hours there is no wait and no time to show: only the error check remains.
      def self.soaking?(verified_at, now:, window:)
        window.positive? && now < verified_at + window
      end

      # `project` and `since` are a column of the outer row (queue) or a value (claim).
      def self.new_staging_errors(project:, since:)
        groups = Errors::Group.arel_table
        events = Errors::Event.arel_table
        staging_events = Errors::Event.where(events[:group_id].eq(groups[:id]))
                                      .where(environment: STAGING)
                                      .where(events[:occurred_at].gteq(since))
        Errors::Group.status_unresolved
                     .where(groups[:project_id].eq(project))
                     .where(groups[:first_seen_at].gteq(since))
                     .where(staging_events.arel.exists)
      end
      private_class_method :new_staging_errors

      # The open error groups first seen in the release that is live in production, with a production event.
      # The link is the release itself, not a time window: an error born before it does not count.
      def self.live_release_errors(project:)
        groups = Errors::Group.arel_table
        events = Errors::Event.arel_table
        releases = Projects::Release.arel_table
        live = Projects::Release.where(releases[:project_id].eq(groups[:project_id]))
                                .where(environment: PRODUCTION, current: true).select(:version)
        production_events = Errors::Event.where(events[:group_id].eq(groups[:id])).where(environment: PRODUCTION)
        Errors::Group.status_unresolved
                     .where(groups[:project_id].eq(project))
                     .where(groups[:first_seen_release].in(live.arel))
                     .where(production_events.arel.exists)
      end
      private_class_method :live_release_errors
    end
  end
end
