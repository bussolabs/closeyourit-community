# frozen_string_literal: true

module Agents
  # CYRA-1223 — every morning at 7, the summary of the day before for every organization with agent work, then the
  # summaries past their retention go. The days before yesterday inside CATCH_UP_DAYS are written too when they
  # have none: a morning the scheduler missed is recovered the next one, and a day already written stays as it is.
  # One run at a time; a second one meanwhile is dropped, and the unique index covers whatever slips through.
  class DailySummaryJob < ApplicationJob
    queue_as :maintenance
    limits_concurrency to: 1, key: "agents_daily_summary", duration: 30.minutes, on_conflict: :discard

    CATCH_UP_DAYS = 3

    def perform(day: nil)
      days = day ? [ Date.parse(day.to_s) ] : recent_days
      organizations.find_each do |organization|
        days.each { |date| Agents::DailySummaries::Write.call(organization:, day: date) }
      end
      Agents::DailySummary.expired.delete_all
    end

    private

    def recent_days
      yesterday = Time.zone.yesterday
      (yesterday - (CATCH_UP_DAYS - 1)..yesterday).to_a
    end

    def organizations
      Organizations::Organization.where(id: Projects::Project.where(id: Ticketing::Ticket.where(
        id: Agents::Workflow.select(:ticket_id)
      ).select(:project_id)).select(:organization_id))
    end
  end
end
