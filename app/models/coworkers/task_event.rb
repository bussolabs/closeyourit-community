# frozen_string_literal: true

module Coworkers
  # The history that follows a task when it changes hands.
  class TaskEvent < ApplicationRecord
    self.filter_attributes += %i[note]
    belongs_to :task, class_name: "Coworkers::Task", inverse_of: :events
    belongs_to :puck, class_name: "Coworkers::Puck", optional: true, inverse_of: false
    attr_readonly :task_id, :kind, :actor_puck_id, :puck_id, :note
  end
end
