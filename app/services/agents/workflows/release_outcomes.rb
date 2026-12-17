# frozen_string_literal: true

module Agents
  module Workflows
    class ReleaseOutcomes
      PERIODS = [ 7, 30 ].freeze
      SIGNALS = %w[feature_used issue_resolved issue_unresolved].freeze
      Window = Data.define(:days, :ends_at, :ready, :errors, :durations, :signals)

      def initialize(ticket:, workflow:, now: Time.current)
        @ticket = ticket
        @start = workflow.release_watch_ends_at.utc - ReleaseWatch::WINDOW if workflow.release_watch_ends_at
        @now = now
      end

      def call
        return [] unless @start

        PERIODS.map.with_index do |days, index|
          stop = @start + days.days
          next Window.new(days, stop, false, nil, nil, {}) if stop > @now

          Window.new(days, stop, true, errors&.slice(index * 2, 2), durations&.slice(index * 2, 2),
                     signals.transform_values { |values| values[index] })
        end
      end

      private

      def production(model)
        model.where(project_id: @ticket.project_id, environment: ReleaseWatch::PRODUCTION,
                    occurred_at: (@start - 30.days)...[ @now, @start + 30.days ].min)
      end

      def aggregates(measure)
        PERIODS.flat_map do |days|
          [ @start - days.days, @start ].map do |from|
            if measure == :errors
              Arel.sql("COUNT(*) FILTER (WHERE occurred_at >= ? AND occurred_at < ?)", from, from + days.days)
            else
              Arel.sql("AVG(duration_ms) FILTER (WHERE occurred_at >= ? AND occurred_at < ?)", from, from + days.days)
            end
          end
        end
      end

      def errors
        return @errors if defined?(@errors)

        group = Errors::Group.find_by(project_id: @ticket.project_id, ticket_id: @ticket.id)
        @errors = production(Errors::Event).where(group_id: group.id).pick(*aggregates(:errors)) if group
      end

      def durations
        return @durations if defined?(@durations)

        group = Metrics::Group.find_by(project_id: @ticket.project_id, ticket_id: @ticket.id)
        @durations = production(Metrics::Sample).where(group_id: group.id).pick(*aggregates(:durations))&.map { |v| v&.round(1) } if group
      end

      def signals
        return @signals if defined?(@signals)

        @signals = {}
        return @signals unless Projects::Project.analytics_collecting.exists?(@ticket.project_id)

        totals = PERIODS.map { |days| Arel.sql("COUNT(*) FILTER (WHERE occurred_at < ?)", @start + days.days) }
        production(Analytics::Pageview).where(name: SIGNALS).where("occurred_at >= ?", @start)
                                       .where("properties->>'ticket_code' = ?", @ticket.code)
                                       .group(:name).pluck(:name, *totals).each { |name, *values| @signals[name] = values }
        @signals
      end
    end
  end
end
