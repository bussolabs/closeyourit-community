# frozen_string_literal: true

module Agents
  module Leases
    # Stops a machine's work on a ticket (CYRA-1134): the workflow stays blocked until a person presses
    # Retry, so another machine does not set off again in the same direction, and the history says who.
    # `actor` nil is the system, stopping a pause that ran past Agents::Constants::LEASE_PAUSE_LIMIT.
    # Runs inside the caller's transaction, with the ticket locked.
    class StopWork < ApplicationService
      KIND = "stopped_by_person"
      PAUSE_LIMIT = "pause_limit"

      def initialize(lease:, actor:)
        @lease = lease
        @actor = actor
      end

      def call
        workflow = @lease.ticket.agent_workflow
        if workflow && !workflow.terminal?
          workflow.lock!
          Agents::Workflows::Block.call(workflow:, phase: stopped_phase(workflow), kind: KIND, reason:)
        end
        Ticketing::RecordActivity.call(ticket: @lease.ticket, action: "agent_work_stopped", actor: @actor,
                                       actor_name: system_name, data: event_data)
      end

      private

      # The pause's author stays in the reason: the system only applied the limit to that pause.
      def reason
        return "#{KIND}: #{@actor.name}" if @actor

        "#{PAUSE_LIMIT}: #{@lease.pause_requested_by&.name}"
      end

      def stopped_phase(workflow)
        @lease.execution_phase.presence ||
          workflow.attempts.status_running.where(external_run_id: @lease.run_id).pick(:phase)
      end

      def system_name = @actor ? nil : I18n.t("member.tickets.activity.system.work_steering")

      def event_data
        { host: @lease.host&.hostname, phase: @lease.execution_phase, run_id: @lease.run_id,
          reason: @actor ? "person" : PAUSE_LIMIT }
      end
    end
  end
end
