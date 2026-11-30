# frozen_string_literal: true

module Agents
  module Staging
    # CYRA-1379 — the trial-release step may answer that the approved code already shipped inside a stable
    # tag. The machine's word does not close a ticket: the server reads the tag on GitHub and closes the work
    # only when the tag contains the approved commit (the review candidate's head, never the declared one).
    class AlreadyInProduction
      STATE = "already-in-production"
      STABLE = Agents::Releases::NextVersion::STABLE
      # A prerequisite still open refuses the done status: looked at again later, nobody is called.
      DEPENDENCY_BLOCKED = "dependency_blocked"

      # The shape of this outcome, owned by the server until the canonical contract in closeyourit-docs
      # carries it: the vendored copy stays byte for byte the pinned one (contracts-sync), as for
      # Agents::PlanSplit::CONTRACT. `$defs` are the vendored ones (Attempts::DeliveryContract). Like the
      # other trial-release results it may come without `contract_version`.
      CONTRACT = {
        "type" => "object",
        "required" => %w[code state tag commit],
        "properties" => {
          "contract_version" => { "enum" => [ 2, 3 ] },
          "code" => { "$ref" => "#/$defs/ticket_code" },
          "state" => { "const" => STATE },
          "tag" => { "type" => "string", "pattern" => "^v\\d+\\.\\d+\\.\\d+$" },
          "commit" => { "type" => "string", "pattern" => "^[0-9a-f]{40}$" },
          "reason" => { "type" => "string" }
        },
        "additionalProperties" => true
      }.freeze

      # The result of the latest accepted trial-release delivery, when it declared this outcome.
      def self.declared(workflow)
        result = workflow.attempts.where(phase: "closer_staging", status: :approved)
                         .order(created_at: :desc).pick(:result)
        result if result.is_a?(Hash) && result["state"] == STATE
      end

      def initialize(workflow:, declared:, client:, now:)
        @workflow = workflow
        @declared = declared
        @client = client
        @now = now
      end

      # nil once the work is closed; otherwise the code of what stopped it (DEPENDENCY_BLOCKED waits).
      # A GitHub error is raised to the caller, which retries on a transient one (VerifyMerge).
      def call
        return "already_in_production_evidence_missing" if candidate&.head_sha.blank? || installation.blank?
        return "already_in_production_not_stable" unless STABLE.match?(tag)

        sha = @client.tag_commit(installation, repo, tag)
        return "already_in_production_tag_missing" if sha.nil?
        return "already_in_production_commit_mismatch" unless sha == @declared["commit"]
        return "already_in_production_not_contained" unless @client.commit_contained?(installation, repo, sha, candidate.head_sha)
        return "already_in_production_not_proved" unless proved?

        close!(sha)
      end

      def tag = @declared["tag"].to_s

      private

      def candidate = @workflow.review_candidate

      def installation = candidate&.repository&.github_installation_id

      def repo = candidate.repository_full_name

      # Where the project proves its releases in production, the tag must be one of them: a stable tag
      # that never went live there is not «already in production».
      def proved?
        proved = @workflow.ticket.project.releases.where(environment: Projects::Release::DEFAULT_ENVIRONMENT)
                          .where.not(proved_at: nil)
        !proved.exists? || proved.exists?(version: [ tag, tag.delete_prefix("v") ])
      end

      # Same writes as Workflows::CloseAlreadyReleased: the prerequisites gate in ChangeStatus has the last
      # word, and when it refuses nothing is closed at all.
      def close!(sha)
        evidence = { "closed_by" => STATE, "release" => tag, "release_sha" => sha, "at" => @now }
        code = nil
        ApplicationRecord.transaction do
          @workflow.lock!
          next if @workflow.terminal?

          state = @workflow.organization.ticket_statuses.active.category_done.ordered.first
          if state.nil?
            code = "already_in_production_no_done_status"
            next
          end

          @workflow.probes.live.each { |probe| probe.update!(closed_at: @now, next_check_at: nil, evidence: probe.evidence.merge(evidence)) }
          @workflow.update!(completed_at: @now, closer_staging_verified_at: @now, closer_staging_next_check_at: nil,
                            closer_staging_last_error_code: nil,
                            blocked_at: nil, blocked_phase: nil, blocked_kind: nil, blocked_reason: nil)
          outcome = Ticketing::ChangeStatus.call(organization: @workflow.organization, ticket: @workflow.ticket,
                                                 status_id: state.id, channel: :workflow)
          next if outcome.ok?

          code = DEPENDENCY_BLOCKED
          raise ActiveRecord::Rollback
        end
        code
      end
    end
  end
end
