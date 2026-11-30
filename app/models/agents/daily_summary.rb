# frozen_string_literal: true

module Agents
  # CYRA-1223 — what the automatic round did on one calendar day (Rome time) in one organization, written the
  # morning after by Agents::DailySummaries::Write. Stored, not recomputed on every visit: the work keeps moving,
  # and the day that is gone has to read as it was. A day with nothing to say has no row.
  class DailySummary < ApplicationRecord
    self.table_name = "agents_daily_summaries"

    # Kept for this long, then deleted by the same morning run: the page shows the recent days, the history of
    # each ticket stays on the ticket.
    RETENTION = 90.days

    belongs_to :organization, class_name: "Organizations::Organization"
    has_many :lines, class_name: "Agents::DailySummaryLine", foreign_key: :summary_id, inverse_of: :summary,
                     dependent: :delete_all

    validates :day, presence: true, uniqueness: { scope: :organization_id }

    scope :newest_first, -> { order(day: :desc) }
    scope :expired, ->(today = Time.zone.today) { where(day: ...(today - RETENTION)) }
  end
end
