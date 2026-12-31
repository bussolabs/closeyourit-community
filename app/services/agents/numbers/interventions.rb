# frozen_string_literal: true

module Agents
  module Numbers
    class Interventions
      ACTIONS = %w[review_rejected review_approved workflow_unblocked agent_launch_confirmed
                   agent_work_paused agent_work_stopped workflow_resumed].freeze

      extend ::Ingest::PiiScrubbing
      Cause = Data.define(:action, :label, :count, :tickets, :sample)
      LABEL = Arel.sql(<<~SQL.squish)
        CASE WHEN action = 'review_rejected'
          THEN lower(regexp_replace(trim(data->>'reason'), '[[:space:]]+', ' ', 'g'))
          ELSE concat_ws(' / ', data->>'phase', data->>'kind') END
      SQL

      def self.causes(projects:, since:)
        rows = events(projects:, since:).where(action: %w[workflow_resumed review_rejected workflow_unblocked])
          .group(:action, LABEL).having("length(trim(#{LABEL})) > 0")
          .order(Arel.sql("COUNT(*) DESC"), :action, LABEL).limit(10)
          .pluck(:action, LABEL, Arel.sql("COUNT(*)"), Arel.sql("COUNT(DISTINCT ticket_id)"),
                 Arel.sql("MIN(ticket_id::text)"))
        samples = Ticketing::Ticket.where(id: rows.map(&:last), project: projects).index_by(&:id)
        rows.filter_map do |action, label, count, tickets, id|
          Cause.new(action, scrub_message(label).first(140), count, tickets, samples[id]) if samples[id]
        end
      end

      def self.events(projects:, since:)
        workflows = Agents::Workflow.where(ticket_id: Ticketing::Ticket.where(project: projects).select(:id))
        Ticketing::Event.joins(:actor)
                        .where(ticket_id: workflows.select(:ticket_id), action: ACTIONS, created_at: since..Time.current,
                               accounts: { kind: Accounts::Account.kinds.fetch("human") })
      end

      def self.call(projects:, since:)
        events(projects:, since:).group(:action)
                        .pluck(:action, Arel.sql("COUNT(*)"), Arel.sql("COUNT(DISTINCT ticket_id)"))
                        .sort_by { |action, count, _| [ -count, action ] }
      end
    end
  end
end
