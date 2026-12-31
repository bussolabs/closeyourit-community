# frozen_string_literal: true

module Coworkers
  # What changed between two summaries, and how fresh the Mac's news were (CYRA-1493).
  class Meeting < ApplicationRecord
    belongs_to :plan, class_name: "Coworkers::MeetingPlan", inverse_of: :meetings
    attr_readonly :plan_id, :scheduled_at, :covers_from, :covers_to, :synced_at, :lines
  end
end
