# frozen_string_literal: true

module Agents
  module Numbers
    class Interventions
      ACTIONS = %w[review_rejected review_approved workflow_unblocked agent_launch_confirmed
                   agent_work_paused agent_work_stopped workflow_resumed].freeze

      def self.call(projects:, since:)
        workflows = Agents::Workflow.where(ticket_id: Ticketing::Ticket.where(project: projects).select(:id))
        Ticketing::Event.joins(:actor)
                        .where(ticket_id: workflows.select(:ticket_id), action: ACTIONS, created_at: since..Time.current,
                               accounts: { kind: Accounts::Account.kinds.fetch("human") })
                        .group(:action)
                        .pluck(:action, Arel.sql("COUNT(*)"), Arel.sql("COUNT(DISTINCT ticket_id)"))
                        .sort_by { |action, count, _| [ -count, action ] }
      end
    end
  end
end
