# frozen_string_literal: true

module Agents
  module DailySummaries
    # CYRA-1223 — writes the summary of one day for one organization, once. A day that already has its summary is
    # left as it was written: a second run, a late run or two runs at once never rewrite it nor make a copy. The
    # unique index decides the race; the loser finds the winner's row.
    class Write
      def self.call(...) = new(...).call

      def initialize(organization:, day:, now: Time.current)
        @organization = organization
        @day = day
        @now = now
      end

      # The summary of the day, or nil when the day had nothing to say.
      def call
        existing = find
        return existing if existing

        lines = Collect.call(organization: @organization, day: @day)
        return nil if lines.empty?

        ApplicationRecord.transaction do
          summary = Agents::DailySummary.create!(organization: @organization, day: @day)
          Agents::DailySummaryLine.insert_all!(
            lines.map { |line| line.merge(summary_id: summary.id, created_at: @now, updated_at: @now) }
          )
          summary
        end
      rescue ActiveRecord::RecordNotUnique, ActiveRecord::RecordInvalid
        find || raise
      end

      private

      def find = Agents::DailySummary.find_by(organization_id: @organization.id, day: @day)
    end
  end
end
