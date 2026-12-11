# frozen_string_literal: true

module Agents
  module Workflows
    # CYRA-1395 — a release of the project newer than the set-aside may carry the fix the run was waiting for (a gem,
    # a scanner, the CI): its delivery starts over. A plan does not change with a release, so planner stops stay.
    # CYRA-1403 — so may a newer automator on the organization's machines: the fix often ships there, planner included.
    # The per-ticket cap of ResumeSetAside keeps a run that always fails from looping.
    class ResumeSetAsideAfterRelease < ApplicationService
      def call
        set_aside.find_each do |ticket|
          next unless (released_since?(ticket) && !on_plan?(ticket)) || machines_updated_since?(ticket)

          ResumeSetAside.call(ticket:, by_server: true)
        end
        Result.ok(nil)
      end

      private

      def set_aside
        Ticketing::Ticket.joins(:agent_workflow).includes(:agent_workflow, :project)
          .merge(Agents::Workflow.where(cancelled_at: nil, completed_at: nil)
                                 .where.not(set_aside_at: nil))
      end

      def on_plan?(ticket)
        ticket.agent_workflow.blocked_phase == "planner"
      end

      def released_since?(ticket)
        Projects::Release.where(project_id: ticket.project_id)
                         .where(created_at: ticket.agent_workflow.set_aside_at..)
                         .where.not(sha: nil) # registered by the CI, not a version seen in the errors
                         .exists?
      end

      # A run set aside before the version was recorded counts as set aside on an older one.
      def machines_updated_since?(ticket)
        newest = newest_version(ticket.project.organization_id)
        return false if newest.nil?

        recorded = ticket.agent_workflow.set_aside_automator_version
        !Gem::Version.correct?(recorded) || Gem::Version.new(newest) > Gem::Version.new(recorded)
      end

      def newest_version(organization_id)
        @newest ||= {}
        @newest.fetch(organization_id) { @newest[organization_id] = Agents::Host.newest_automator_version(organization_id) }
      end
    end
  end
end
