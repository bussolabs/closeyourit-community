# frozen_string_literal: true

module Coworkers
  class Assignment < ApplicationRecord
    self.table_name = "coworkers_assignments"

    belongs_to :organization, class_name: "Organizations::Organization"
    belongs_to :run, class_name: "Coworkers::Run", optional: true
    belongs_to :proposal, class_name: "Assistant::Proposal", optional: true
    has_many :events, -> { order(:position) }, class_name: "Coworkers::Assignments::Event",
             foreign_key: :assignment_id, inverse_of: :assignment, dependent: :restrict_with_exception
    has_one :file_proof, class_name: "Coworkers::FileProof", foreign_key: :assignment_id, inverse_of: :assignment,
                         dependent: :restrict_with_exception

    scope :open_work, -> { where(status: %w[waiting reserved]) }

    def waiting? = status == "waiting"

    def matches?(ticket, proposal)
      ticket_id == ticket.id && version == ticket.execution_version && proposal_id == ticket.execution_proposal_id &&
        proposal_id == proposal.id && account_id == proposal.account_id && run_id == proposal.coworkers_run_id &&
        project_id == ticket.project_id && organization_id == proposal.organization_id &&
        puck_id == proposal.coworkers_run&.puck_id
    end
  end
end
