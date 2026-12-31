# frozen_string_literal: true

module Agents
  # CYRA-1223 — one fact of a daily summary, tied to its ticket and to the project the ticket was in that day.
  #
  # started: the agents took the ticket on. plan_approved / delivery_approved: a step passed with no person, the
  # rule that passed it in `phase`. released: the work ended, with deployment evidence checked separately; `hands_off` is the rule of the numbers
  # page (no person signed plan, delivery or production), `marked_by_person` says a person closed it with «mark as
  # released». blocked: the work stopped that day, at `phase`, for `reason`. waiting: when the summary was written
  # the work was waiting for a person's decision at `phase`.
  class DailySummaryLine < ApplicationRecord
    self.table_name = "agents_daily_summary_lines"

    KINDS = %w[started plan_approved delivery_approved released blocked waiting].freeze
    # The facts that make a day worth a summary: waits alone are the same list every morning, not news.
    NEWS_KINDS = (KINDS - %w[waiting]).freeze
    REASON_LENGTH = 500

    belongs_to :summary, class_name: "Agents::DailySummary", inverse_of: :lines
    belongs_to :ticket, class_name: "Ticketing::Ticket"
    belongs_to :project, class_name: "Projects::Project"

    validates :kind, inclusion: { in: KINDS }
  end
end
