# frozen_string_literal: true

module Coworkers
  module Assignments
    class Event < ApplicationRecord
      self.table_name = "coworkers_assignment_events"

      belongs_to :assignment, class_name: "Coworkers::Assignment", inverse_of: :events

      def readonly? = persisted?
    end
  end
end
