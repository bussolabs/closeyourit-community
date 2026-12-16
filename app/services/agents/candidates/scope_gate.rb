# frozen_string_literal: true

module Agents
  module Candidates
    # CYRA-1291 — reads the files the pull request really changed and leaves to a person what ScopeCheck flags.
    # Files outside the plan and removed tests are only recorded (CYRA-1292).
    class ScopeGate < DeliveryGate
      ACTION_STOPPED = "delivery_scope_stopped"
      ACTION_WOULD_STOP = "delivery_scope_would_stop"
      ACTION_OUTSIDE_PLAN = "delivery_scope_outside_plan"
      ACTION_TESTS_REMOVED = "delivery_scope_tests_removed"

      # CYRA-1221 — a run marked at its approval is checked whatever the project's mode: with no new test lines, or
      # with a file list that cannot be read, it goes to a person also when the check is off or a dry run. Every
      # other reason keeps following the mode.
      def stops?
        return super unless guarded?

        verdict = read_verdict
        record!(verdict)
        stopping?(verdict)
      end

      private

      def client = @client ||= Github::Client.new

      def guarded? = @workflow.guarded_hold_hours.present?

      # An unreadable file list is not a clean one: switched on, or on a marked run, it goes to a person; in a dry
      # run it says nothing.
      def read_verdict
        files = client.pull_request_files(@candidate.repository.github_installation_id,
                                          @candidate.repository_full_name, @candidate.number)
        check(paths: files[:paths], truncated: files[:truncated], files: files[:files])
      rescue Github::Client::Error
        enforcing? || guarded? ? check(paths: [], truncated: true) : nil
      end

      # CYRA-1221 — a run marked at its approval must deliver dedicated tests.
      def check(paths:, truncated:, files: [])
        ScopeCheck.call(paths:, declared_paths:, organization: @workflow.organization, project:, truncated:, files:,
                        guarded: guarded?)
      end

      def stopping?(verdict)
        return verdict.review? if enforcing?

        guarded? && verdict.guarded_review?
      end

      # Off records only the stop of a marked run: otherwise the check is not running.
      def record!(verdict)
        action = action_for(verdict)
        record_event!(action, verdict.to_h) if action
        return if mode == ScopeCheck::MODE_OFF

        record_event!(ACTION_TESTS_REMOVED, verdict.to_h.slice(:tests_removed, :tests_delta)) if verdict.tests_weakened?
      end

      def action_for(verdict)
        return ACTION_STOPPED if stopping?(verdict)
        return if mode == ScopeCheck::MODE_OFF
        return ACTION_WOULD_STOP if verdict.review?

        ACTION_OUTSIDE_PLAN if verdict.outside_plan.any?
      end
    end
  end
end
