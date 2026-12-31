# frozen_string_literal: true

module Coworkers
  class PlanBranch < ApplicationRecord
    self.table_name = "coworkers_plan_branches"
    self.filter_attributes += %i[terms fingerprint]
    belongs_to :organization, class_name: "Organizations::Organization"
    belongs_to :proposal, class_name: "Assistant::Proposal", optional: true
    has_one :assignment, class_name: "Coworkers::Assignment", foreign_key: :proposal_id, primary_key: :proposal_id

    attr_readonly :terms, :fingerprint, :version, :proposal_id, :organization_id, :account_id, :device_id,
                  :project_id, :run_id, :ticket_id, :expires_at

    def snapshot
      terms.except("content_version", "mandate").merge("id" => id, "group_id" => run_id, "version" => version,
                                            "digest" => fingerprint, "status" => status)
    end
  end
end
