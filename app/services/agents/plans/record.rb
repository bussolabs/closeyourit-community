# frozen_string_literal: true

module Agents
  module Plans
    # Writes the plan an agent delivered and marks the ticket as planned. Inside the delivery's transaction.
    module Record
      def self.call(workflow:, attempt:, result:)
        version = result["contract_version"].to_i.clamp(1, TicketItems::VERSION)
        structured = version >= 2
        content = structured ? result.fetch("plan") : {}
        plan = Agents::Plan.create!(
          workflow:, attempt:, contract_version: version, content:,
          decision_brief: (result["decision_brief"] if structured),
          technical_analysis: structured ? Agents::PlanDocument.technical_analysis(content) : result.fetch("technical_analysis"),
          mixed_parts: result["mixed_parts"], notes: result.fetch("notes"),
          ticket_snapshot_digest: workflow.ticket_snapshot_digest, **acceptance(workflow, result, version)
        )
        workflow.update!(planned_at: Time.current)
        plan
      end

      # CYRA-1319 — a v3 plan keeps no list of its own: it records the ticket items it proves and the ones it proposes.
      def self.acceptance(workflow, result, version)
        if version == TicketItems::VERSION
          { scenarios: [], definition_of_done: TicketItems.snapshot(workflow.ticket, result) }
        else
          { scenarios: result.fetch("scenarios"), definition_of_done: result.fetch("definition_of_done") }
        end
      end
      private_class_method :acceptance
    end
  end
end
