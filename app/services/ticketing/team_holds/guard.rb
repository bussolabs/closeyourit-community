# frozen_string_literal: true

module Ticketing
  module TeamHolds
    # Closing and unresolved review failures do not expire with agent activity. CYRA-1310
    module Guard
      def self.held?(workflow)
        workflow.present? && !workflow.terminal? &&
          (workflow.closing? || workflow.phase == "review_blocked")
      end

      def self.customer?(ticket:, actor:)
        Connections::Membership.customer?(account: actor, organization: ticket.project.organization)
      end

      def self.refuse(ticket:, workflow:, actor:, code:)
        NotifyJob.perform_later(ticket_id: ticket.id, workflow_id: workflow.id,
                                customer_id: actor.id, fingerprint: fingerprint(workflow))
        Result.err(AppError.new(I18n.t("member.tickets.errors.team_holds_ticket"), code:, status: :conflict))
      end

      # Prefer the stop, then the failed attempt, then the current release/run. Microseconds keep
      # distinct stops within a second separate. CYRA-1310
      def self.fingerprint(workflow)
        return "blocked:#{workflow.blocked_at.iso8601(6)}" if workflow.blocked_at?

        if workflow.phase == "review_blocked"
          return "failed:#{workflow.attempts.status_review_failed.order(:created_at, :id).last&.id}"
        end

        "run:#{(workflow.autopilot_approved_at || workflow.triage_started_at)&.iso8601(6)}"
      end
    end
  end
end
