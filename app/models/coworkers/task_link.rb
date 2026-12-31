# frozen_string_literal: true

module Coworkers
  # The task waits for its blocker.
  class TaskLink < ApplicationRecord
    belongs_to :task, class_name: "Coworkers::Task", inverse_of: :links
    belongs_to :blocker, class_name: "Coworkers::Task", inverse_of: false
  end
end
