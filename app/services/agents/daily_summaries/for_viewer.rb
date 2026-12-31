# frozen_string_literal: true

module Agents
  module DailySummaries
    # CYRA-1223 — the stored summaries of an organization as one person reads them: only the tickets they decide on
    # (Agents::Workflows::CtoProjects, the rule of the approvals queue) among those they see, the number on top
    # counted on those alone, and a day left with nothing for them dropped. One summary is written per
    # organization; the reading is what changes per person. The lines and their tickets load in one go.
    class ForViewer
      # Newest first, the most recent summaries only: the older ones stay until their retention ends.
      LIMIT = 30

      Day = Data.define(:summary, :lines) do
        def day = summary.day
        def written_at = summary.created_at
        def of(kind) = lines.select { |line| line.kind == kind }
        def released = of("released")
        def verified
          released.select do |line|
            at = line.ticket.agent_workflow&.verified_deployment_at
            at && at == line.occurred_at && line.project_id == line.ticket.project_id
          end
        end

        def hands_off = released.count(&:hands_off)
        def marked_by_person = released.count(&:marked_by_person)
        def automatic = lines.select { |line| line.kind.in?(%w[plan_approved delivery_approved]) }
      end

      def self.call(...) = new(...).call

      def initialize(account:, organization:, visible_projects:, visible_tickets:)
        @account = account
        @organization = organization
        @visible_projects = visible_projects
        @visible_tickets = visible_tickets
      end

      def call
        summaries = Agents::DailySummary.where(organization_id: @organization.id).newest_first.limit(LIMIT).to_a
        return [] if summaries.empty?

        lines = decided(Agents::DailySummaryLine.where(summary_id: summaries.map(&:id)))
                .includes(ticket: %i[project agent_workflow]).order(:occurred_at, :id).to_a.group_by(&:summary_id)
        summaries.filter_map { |summary| Day.new(summary:, lines: lines[summary.id]) if lines.key?(summary.id) }
      end

      private

      def decided(relation)
        scoped = relation.joins(:ticket).where(ticket_id: @visible_tickets.select(:id))
        Agents::Workflows::CtoProjects.decided_tickets(scoped, account: @account, organization: @organization,
                                                               visible_projects: @visible_projects)
      end
    end
  end
end
