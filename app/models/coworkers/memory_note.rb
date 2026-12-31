module Coworkers
  # Something a Puck asked to remember. A note from a chat waits for the owner: tickets, logs and pages can
  # carry instructions, so nothing it learns there applies by itself (CYRA-1012). A note from a delivered task
  # applies at once: the Puck read only the project, and the tests passed (CYRA-1507).
  class MemoryNote < ApplicationRecord
    self.table_name = "coworkers_memory_notes"
    STATUSES = %w[pending active dismissed].freeze
    MAX_PENDING = 50
    MAX_ACTIVE = 30

    belongs_to :puck, class_name: "Coworkers::Puck"
    belongs_to :run, class_name: "Coworkers::Run", optional: true
    belongs_to :task_attempt, class_name: "Coworkers::TaskAttempt", optional: true, inverse_of: false
    validates :body, presence: true, length: { maximum: 500 }
    validates :status, inclusion: { in: STATUSES }

    scope :pending, -> { where(status: "pending") }
    scope :active, -> { where(status: "active") }
  end
end
