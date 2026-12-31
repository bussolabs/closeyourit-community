# frozen_string_literal: true

module Coworkers
  # The hour a person wants the daily summary, on their own clock (CYRA-1493).
  class MeetingPlan < ApplicationRecord
    belongs_to :organization, class_name: "Organizations::Organization", inverse_of: false
    belongs_to :account, class_name: "Accounts::Account", inverse_of: false
    has_many :meetings, -> { order(scheduled_at: :desc) }, class_name: "Coworkers::Meeting", foreign_key: :plan_id, inverse_of: :plan, dependent: :delete_all

    validates :hour, inclusion: { in: 0..23 }
    validates :minute, inclusion: { in: 0..59 }
    validates :time_zone, inclusion: { in: ->(_) { TZInfo::Timezone.all_identifiers } }
    before_validation :plan_next, if: -> { new_record? || (changed & %w[hour minute time_zone paused]).any? }

    scope :due, ->(at) { where(paused: false, next_run_at: ..at) }

    # Local wall time: the hour stays the same when the clocks change, and each day has one slot.
    def next_after(time)
      zone = ActiveSupport::TimeZone[time_zone]
      today = time.in_time_zone(zone).to_date
      [ today, today + 1, today + 2 ].map { |day| zone.local(day.year, day.month, day.day, hour, minute) }.find { |slot| slot > time }
    end

    private

    def plan_next
      return unless (0..23).cover?(hour) && (0..59).cover?(minute) && ActiveSupport::TimeZone[time_zone.to_s]

      self.next_run_at = next_after(Time.current)
    end
  end
end
