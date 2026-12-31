# frozen_string_literal: true

module Agents
  module Workflows
    # CYRA-1364 — a ticket allowed again after its work was set aside (ExhaustedBudget) starts over from triage,
    # with a fresh budget. CYRA-1390 — a run a person cancelled starts over the same way. A person needs the
    # same role as the restart button; the server's own restart is capped per ticket so it cannot loop.
    # CYRA-1382 — a run set aside now stays open and stopped, and the ticket stays allowed: what brings it here
    # is a change to the ticket, which takes back the automatic go-ahead until the advice gives it again
    # (Ticketing::AutoDecideAgentEligibility). The runs set aside before that are closed, and still resumed.
    class ResumeSetAside < ApplicationService
      AUTOMATIC_LIMIT = 2

      # Result.ok(:restarted | :needs_admin | :limit_reached), or Result.ok(nil) when there is nothing to resume.
      def initialize(ticket:, actor: nil, by_server: false)
        @ticket = ticket
        @actor = actor
        @by_server = by_server
      end

      def call
        outcome = nil
        ApplicationRecord.transaction do
          @ticket.lock!
          next unless Coworkers::Assignments::Route::QUEUED.include?(@ticket.execution_destination)
          workflow = @ticket.agent_workflow
          next unless resumable?(workflow)

          outcome = refusal || restart(workflow)
        end
        outcome || Result.ok(nil)
      end

      # What a person reads after allowing the ticket, the same on the page and in the CLI: nil when nothing is closed.
      def self.outcome_key(ticket, result)
        outcome = result&.ok? ? result.value : nil
        return outcome.to_s if outcome

        "cancelled" if ticket.agent_workflow&.cancelled_at?
      end

      def self.automatic_limit_reached?(ticket)
        count = ticket.events.where(action: "workflow_resumed_automatically").count
        return false if count < AUTOMATIC_LIMIT
        return false if count <= AUTOMATIC_LIMIT + 1 && recoverable_claude_startup?(ticket)
        return true if count > AUTOMATIC_LIMIT

        !recoverable_mise_failure?(ticket)
      end

      # CYRA-1418: a review that never started may retry across this specific fix only.
      CLAUDE_TEMP_FIX = Gem::Version.new("0.72.4")
      CLAUDE_TEMP_ERROR = %r{EROFS: read-only file system, mkdir '/tmp/claude-[0-9]+'}

      def self.recoverable_claude_startup?(ticket)
        workflow = ticket.agent_workflow
        return false unless ExhaustedBudget.held?(workflow) && workflow.blocked_kind == "review_fault"
        return false unless workflow.blocked_phase == "autopilot" && workflow.set_aside_automator_version.present?

        previous = Gem::Version.create(workflow.set_aside_automator_version) if Gem::Version.correct?(workflow.set_aside_automator_version)
        return false unless previous && previous < CLAUDE_TEMP_FIX

        current = Agents::Host.newest_automator_version(ticket.project.organization_id)
        return false unless current && Gem::Version.new(current) >= CLAUDE_TEMP_FIX

        attempts = workflow.attempts.where(phase: "autopilot").order(created_at: :desc).limit(3).to_a
        attempts.size == 3 && attempts.all? do |attempt|
          attempt.status == "failed" && attempt.review_fault == "transient" &&
            attempt.failure_reason.to_s.start_with?("review not produced by a technical fault (transient),") &&
            CLAUDE_TEMP_ERROR.match?(attempt.failure_reason)
        end
      end

      # CYRA-1415: before 0.71.8 a mise shim could fail before the engine started. Only this historical
      # failure qualifies, once. Keep the existing stop, permission and release checks in the caller.
      MISE_FAILURE_COUNT = 4
      MISE_FIX_PUBLISHED_AT = Time.utc(2026, 12, 13, 18, 14)
      MISE_FIX_VERSION = Gem::Version.new("0.71.8")

      def self.recoverable_mise_failure?(ticket)
        workflow = ticket.agent_workflow
        return false unless workflow&.set_aside_at && workflow.set_aside_at < MISE_FIX_PUBLISHED_AT
        return false unless workflow.blocked_kind == "attempt_limit" && workflow.blocked_phase == "autopilot"
        return false unless workflow.blocked_reason.to_s.start_with?("attempt_limit: autopilot machine faults ")

        version = Agents::Host.newest_automator_version(ticket.project.organization_id)
        return false if version.nil? || Gem::Version.new(version) < MISE_FIX_VERSION

        attempts = workflow.attempts.where(phase: "autopilot").order(created_at: :desc).limit(MISE_FAILURE_COUNT).to_a
        attempts.size == MISE_FAILURE_COUNT && attempts.all? { |attempt| mise_trust_failure?(attempt) }
      end

      def self.mise_trust_failure?(attempt)
        reason = attempt.failure_reason.to_s
        attempt.status == "failed" && attempt.review_fault.nil? &&
          reason.start_with?("session ended without a delivery: status=failure, error=C001-EXEC-003, exit=1;") &&
          reason.include?("mise ERROR") && reason.include?("mise.jdx.dev/cli/trust.html")
      end

      private

      # R-3: an approved delivery owns its release number and is never set aside; checked again all the same.
      # CYRA-1390 — a run a person cancelled starts over too: allowing the ticket is the decision that it is worked.
      def resumable?(workflow)
        (ExhaustedBudget.set_aside?(workflow) || workflow&.cancelled_at?) && !workflow.autopilot_approved_at? &&
          @ticket.agent_eligibility_allowed? && !@ticket.status&.category_done?
      end

      def refusal
        return Result.ok(:needs_admin) unless @by_server || admin?

        Result.ok(:limit_reached) if @by_server && self.class.automatic_limit_reached?(@ticket)
      end

      # Restart asks a person for a CLOSED run; an open one stopped by the server is started over the way the
      # server starts over a stopped run (its machine lease goes too). The role was checked in #refusal.
      def restart(workflow)
        cause = { kind: workflow.blocked_kind, phase: workflow.blocked_phase }.compact_blank
        result = Restart.call(workflow:, actor: @actor, by_server: @by_server || !workflow.cancelled_at?)
        return result if result.err?

        Ticketing::RecordActivity.call(ticket: @ticket, actor: @actor, data: cause, actor_name: (system_actor if @by_server),
                                       action: @by_server ? "workflow_resumed_automatically" : "workflow_resumed")
        Result.ok(:restarted)
      end

      def admin?
        @ticket.project.organization.memberships.find_by(account: @actor)&.role.in?(%w[admin owner])
      end

      def system_actor = I18n.t("agents.supporter.activity_actor")
    end
  end
end
