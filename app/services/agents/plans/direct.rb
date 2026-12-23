# frozen_string_literal: true

module Agents
  module Plans
    # CYRA-1452 — the plan a triage attached for a small ticket. It is kept only when the project has the fast
    # lane on and the plan passes every one of its rules: the work then skips the planner. In any other case
    # nothing is written and the planner runs as always, so a bad plan never costs the triage its delivery.
    class Direct
      VALIDATOR = Agents::Attempts::DeliveryContract::RESULT_VALIDATORS.fetch(TicketItems::VERSION).fetch("planner_result")

      def self.call(...) = new(...).call

      def initialize(workflow:, attempt:, triage:)
        @workflow = workflow
        @attempt = attempt
        @triage = triage
      end

      # True when the plan was approved here.
      def call
        return false unless @workflow.ticket.project.fast_lane_mode == FastLane::MODE_ON
        return false unless @triage["direct_plan"].is_a?(Hash) && VALIDATOR.valid?(result)

        approved = approve
        # The rollback undoes the rows, not the attributes already set on this record.
        @workflow.reload unless approved
        approved
      end

      private

      def approve
        ApplicationRecord.transaction(requires_new: true) do
          plan = Record.call(workflow: @workflow, attempt: @attempt, result:)
          FastLane.call(workflow: @workflow, plan:, triage: @triage) || raise(ActiveRecord::Rollback)
        end || false
      rescue ActiveRecord::RecordInvalid, TicketItems::Stale
        false
      end

      def result
        @result ||= @triage["direct_plan"].merge("contract_version" => TicketItems::VERSION, "code" => @workflow.ticket.code,
                                                 "state" => "submitted-for-approval")
      end
    end
  end
end
