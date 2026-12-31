# frozen_string_literal: true

module Coworkers
  # One piece of a goal with a single owner. Once approved it is a ticket the machines never take.
  class Task < ApplicationRecord
    self.filter_attributes += %i[title outcome]
    belongs_to :goal, class_name: "Coworkers::Goal", inverse_of: :tasks
    belongs_to :parent, class_name: "Coworkers::Task", optional: true, inverse_of: false
    belongs_to :project, class_name: "Projects::Project", inverse_of: false
    belongs_to :team, class_name: "Coworkers::Team", inverse_of: false
    belongs_to :puck, class_name: "Coworkers::Puck", optional: true, inverse_of: false
    belongs_to :ticket, class_name: "Ticketing::Ticket", optional: true, inverse_of: false
    has_many :links, class_name: "Coworkers::TaskLink", inverse_of: :task, dependent: :delete_all
    has_many :events, -> { order(:created_at, :id) }, class_name: "Coworkers::TaskEvent", inverse_of: :task, dependent: :delete_all
    has_many :attempts, -> { order(:created_at, :id) }, class_name: "Coworkers::TaskAttempt", inverse_of: :task, dependent: :delete_all
    has_many :blockers, through: :links
    attr_readonly :organization_id, :account_id, :goal_id, :project_id, :author_puck_id, :position

    # Tries on one task before it reaches the person, whoever keeps passing it on.
    TRIES = 6

    validates :title, presence: true, length: { maximum: 120 }
    validates :outcome, presence: true, length: { maximum: 1000 }
    validate :inside_project

    def self.folder?(value)
      value.is_a?(String) && value.ascii_only? && value.bytesize.between?(1, 240) &&
        value.split("/", -1).all? { |part| Plans::Terms::COMPONENT.match?(part) && !part.end_with?(".") }
    end

    def closed? = %w[done cancelled].include?(status)
    def pending_decision? = %w[delivered blocked failed].include?(status)

    # A cancelled task does not hold the next one, which starts knowing about it.
    def ready? = status == "open" && puck&.role_enabled? && blockers.all?(&:closed?)

    def worn_out?
      since_answer.size >= TRIES
    end

    def delivered_since_answer = since_answer.count { |attempt| attempt.status == "delivered" }

    # Who can judge it: the lead, or the director when the lead did the work.
    def judge(lead_id) = status == "delivered" && attempts.last&.puck_id == lead_id ? "director" : "lead"

    # What happened so far, oldest first, for whoever takes or judges the task.
    def history
      (events.map { |event| [ event.created_at, { kind: event.kind, note: event.note, name: event.puck&.name } ] } +
        attempts.reject { |item| item.status == "working" }.map { |item| [ item.finished_at, { kind: item.status, note: item.note, name: item.puck.name } ] })
        .sort_by(&:first).map(&:last)
    end

    private

    def since_answer
      asked = events.select { |event| event.kind == "reopened" }.map(&:created_at).max
      attempts.select { |attempt| asked.nil? || attempt.created_at > asked }
    end

    def inside_project
      errors.add(:folder, :invalid) unless self.class.folder?(folder)
    end
  end
end
