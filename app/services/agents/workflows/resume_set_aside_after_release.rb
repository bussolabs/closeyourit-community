# frozen_string_literal: true

module Agents
  module Workflows
    # CYRA-1395 — a release of the project newer than the set-aside may carry the fix the run was waiting for (a gem,
    # a scanner, the CI): its delivery starts over. A plan does not change with a release, so planner stops stay.
    # The per-ticket cap of ResumeSetAside keeps a run that always fails from looping.
    class ResumeSetAsideAfterRelease < ApplicationService
      def call
        tickets.find_each { |ticket| ResumeSetAside.call(ticket:, by_server: true) }
        Result.ok(nil)
      end

      private

      def tickets
        workflows = Agents::Workflow.table_name
        released_since = Projects::Release.where("#{Projects::Release.table_name}.project_id = #{Ticketing::Ticket.table_name}.project_id")
                                          .where("#{Projects::Release.table_name}.created_at > #{workflows}.set_aside_at")
                                          .where.not(sha: nil) # registered by the CI, not a version seen in the errors
        Ticketing::Ticket.joins(:agent_workflow)
          .merge(Agents::Workflow.where(cancelled_at: nil, completed_at: nil)
                                 .where.not(set_aside_at: nil).where.not(blocked_phase: "planner"))
          .where(released_since.arel.exists)
      end
    end
  end
end
