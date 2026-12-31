# frozen_string_literal: true

module Coworkers
  module Meetings
    # One summary for the slot that is due, from saved facts and without asking a model. While the Mac is away the
    # slot waits: when it is back the person gets one updated summary, however many days were missed.
    class Write < ApplicationService
      FIRST = 1.day

      def initialize(plan:, at: Time.current)
        @plan = plan
        @at = at
      end

      def call
        @plan.with_lock do
          next Result.ok(nil) if @plan.paused? || @plan.next_run_at > @at
          next pause unless Connections::CoworkerMembership.internal(@plan.organization).exists?(account_id: @plan.account_id)
          next Result.ok(nil) unless mac&.online?

          from = @plan.meetings.first&.covers_to || (@at - FIRST)
          meeting = @plan.meetings.create!(scheduled_at: @plan.next_run_at, covers_from: from, covers_to: @at, synced_at: mac.last_seen_at, lines: lines(from))
          @plan.update!(next_run_at: @plan.next_after(@at))
          Result.ok(meeting)
        end
      end

      private

      def pause
        @plan.update!(paused: true)
        Result.ok(nil)
      end

      def mac
        @mac ||= Device.macs.live.find_by(account_id: @plan.account_id, organization_id: @plan.organization_id)
      end

      # What changed, plus every decision that still waits for the person.
      def lines(from)
        projects = Authorization::VisibleScope.new(account: @plan.account, organization: @plan.organization).projects
        overview = Goals::Overview.new(account: @plan.account, organization: @plan.organization, projects:, days: Goals::Overview::DAYS.last)
        overview.rows.select { |row| row.since > from || row.who == "owner" }.map do |row|
          { "task" => row.task.id, "state" => row.state, "reason" => row.reason, "details" => row.details, "who" => row.who, "name" => row.name,
            "proof" => row.task.attempts.any? { |attempt| attempt.evidence.present? } }
        end
      end
    end
  end
end
