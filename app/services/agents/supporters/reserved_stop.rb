# frozen_string_literal: true

module Agents
  module Supporters
    # CYRA-1385 — a person is called only for secrets, money and deleting data. A supporter's "stop" whose reason
    # touches none of them is read as the way back it would otherwise be: a retry with the reason as the guidance
    # for a stopped run, a revision with the reason as the finding for a plan. Only a stop on a reserved topic
    # stays a safety stop, which only a person lifts (Workflows::SafetyStop).
    module ReservedStop
      module_function

      def soften(verdict, project:, as:, reason_key:)
        return verdict unless verdict["recommendation"] == "stop"
        return verdict if reserved?(verdict, project)

        reason = verdict["rationale"].to_s.strip
        verdict.merge("recommendation" => as, "stop_softened" => true,
                      reason_key => [ verdict[reason_key], reason ].flatten.compact_blank.join("\n"))
      end

      def reserved?(verdict, project)
        text = [ verdict["rationale"], Array(verdict["bypass_signals"]).join(" ") ].join("\n")
        ReservedTopics.new(organization: project.organization, project:).match(text:).any?
      end
    end
  end
end
