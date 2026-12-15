# frozen_string_literal: true

module Agents
  # Provenance and pending intent belong to the ticket, not its replaceable workflow. CYRA-1335
  class PullRequestOperation < ApplicationRecord
    belongs_to :ticket, class_name: "Ticketing::Ticket"
    belongs_to :repository, class_name: "Github::Repository"
    attr_readonly :ticket_id, :repository_id, :number, :origin_workflow_id, :origin_attempt_id, :origin_started_at, :recorded_at

    validates :number, numericality: { only_integer: true, greater_than: 0 }
    validates :desired_state, inclusion: { in: %w[open closed] }
    validate :same_project
    after_commit :enqueue, if: :pending?

    def self.record!(candidate)
      return unless candidate.repository&.project_id == candidate.workflow.ticket.project_id

      find_or_create_by!(repository: candidate.repository, number: candidate.number) do |record|
        record.assign_attributes(ticket: candidate.workflow.ticket, origin_workflow_id: candidate.workflow_id,
                                 origin_attempt_id: candidate.attempt_id, origin_started_at: candidate.workflow.created_at,
                                 recorded_at: Time.current, workflow_id: candidate.workflow_id,
                                 operation_key: SecureRandom.uuid)
      end
    end

    def self.request!(workflow, state)
      where(ticket_id: workflow.ticket_id).find_each do |record|
        next if record.workflow_id == workflow.id && record.desired_state == state

        record.update!(workflow_id: workflow.id, desired_state: state, operation_key: SecureRandom.uuid,
                       pending: true, last_error: nil)
      end
    end

    private

    def same_project
      errors.add(:repository, "must belong to the ticket project") unless repository&.project_id == ticket&.project_id
    end

    def enqueue
      Agents::PullRequestOperationJob.perform_later(id)
    rescue ActiveJob::EnqueueError
      update_columns(last_error: "enqueue_failed")
    end
  end
end
