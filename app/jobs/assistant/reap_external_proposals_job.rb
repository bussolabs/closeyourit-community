module Assistant
  # Recovery never resends: a client deadline cannot stop a remote side effect (CYRA-1263).
  class ReapExternalProposalsJob < ApplicationJob
    queue_as :maintenance
    limits_concurrency to: 1, key: "periodic", duration: 5.minutes, on_conflict: :discard

    def perform
      Proposal.kind_external_tool.status_running.where("execution_started_at <= ?", 60.seconds.ago).find_each do |proposal|
        proposal.with_lock do
          next unless proposal.status_running? && proposal.execution_started_at <= 60.seconds.ago

          proposal.update!(status: :uncertain, error_code: "R504-PROPOSAL-001")
        end
      end
    end
  end
end
