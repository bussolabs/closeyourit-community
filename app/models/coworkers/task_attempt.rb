# frozen_string_literal: true

module Coworkers
  # One try of one Puck at one task, with what it delivered or the reason it stopped.
  class TaskAttempt < ApplicationRecord
    TTL = 45.seconds
    LIMIT = 15.minutes

    self.filter_attributes += %i[note evidence]
    belongs_to :task, class_name: "Coworkers::Task", inverse_of: :attempts
    belongs_to :puck, class_name: "Coworkers::Puck", inverse_of: false
    attr_readonly :task_id, :puck_id, :device_id

    scope :working, -> { where(status: "working") }

    def live?(now = Time.current) = status == "working" && expires_at > now
  end
end
