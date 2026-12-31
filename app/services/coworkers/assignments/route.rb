# frozen_string_literal: true

module Coworkers
  module Assignments
    # The proposal is locked by Confirm. Nothing supplied by a lease client selects the destination.
    class Route
      DESTINATIONS = %w[manual automator puckies].freeze
      QUEUED = %w[legacy automator].freeze

      def self.conflict
        Result.err(AppError.new(I18n.t("member.assistant.proposals.errors.assignment_unavailable"),
                                code: "R409-QUEUE-008", status: :conflict))
      end

      def initialize(proposal:, account:, organization:)
        @proposal = proposal
        @account = account
        @organization = organization
        @payload = proposal.payload
      end

      def assign(ticket, receipt: nil)
        return self.class.conflict if Preview.local?(@proposal) && !Preview.accepted?(@proposal, receipt)
        return replay(ticket) if @proposal.status_confirmed?
        return self.class.conflict unless @proposal.confirmable?
        return self.class.conflict unless DESTINATIONS.include?(@payload["destination"])
        return self.class.conflict unless valid?(ticket, ticket.execution_version)
        return self.class.conflict if ticket.execution_claim_id?
        return self.class.conflict if protected_plan?(ticket)

        ticket.update!(execution_destination: @payload.fetch("destination"),
                       execution_version: ticket.execution_version + 1, execution_proposal_id: @proposal.id)
        Ledger.replace(ticket, @proposal, expires_at)
        Result.ok(ticket)
      end

      def valid?(ticket, version)
        return false if Preview.local?(@proposal) && !Preview.current?(@proposal, ticket, version)

        @proposal.kind_start_agent_work? && @proposal.origin == "user" && @proposal.account_id == @account.id &&
          @proposal.organization_id == @organization.id && @payload["project_id"] == ticket.project_id &&
          @payload["ticket_id"] == ticket.id && @payload["execution_version"].eql?(version) &&
          expires_at && expires_at > Agents::Leases::Clock.current &&
          authorized?(ticket) && available?(ticket)
      end

      def expires_at
        Time.iso8601(@payload["expires_at"]) if @payload["expires_at"].is_a?(String)
      rescue ArgumentError
        nil
      end

      private

      def protected_plan?(ticket)
        return false unless Rails.env.local?
        pending = PlanBranch.where(ticket_id: ticket.id, status: "pending", account_id: @account.id,
                                   device_id: Device.macs.live.select(:id), proposal_id: Assistant::Proposal.status_pending.select(:id))
        return true if pending.where("expires_at > ?", Agents::Leases::Clock.current).exists?

        existing = Assignment.open_work.where(ticket_id: ticket.id)
        return existing.exists? if @payload.key?("plan_id")

        PlanBranch.exists?(proposal_id: existing.select(:proposal_id))
      end

      def replay(ticket)
        return self.class.conflict unless ticket.execution_destination == "puckies" && @proposal.result_id == ticket.id
        return self.class.conflict unless valid?(ticket, ticket.execution_version - 1)

        record = Assignment.open_work.lock.find_by(ticket_id: ticket.id)
        return self.class.conflict unless record&.matches?(ticket, @proposal) && record.expires_at > Agents::Leases::Clock.current

        Result.ok(ticket)
      end

      def authorized?(ticket)
        project = ticket.project
        return false unless project.organization_id == @organization.id && @account.human?
        return false unless Connections::CoworkerMembership.internal(@organization).exists?(account_id: @account.id)

        return false unless permitted_run?(@proposal.coworkers_run, project.id)

        resolver = Authorization::Resolver.new(account: @account, organization: @organization)
        resolver.can?("tickets.assign", scope: project) && resolver.can?("tickets.edit", scope: project) &&
          Authorization::VisibleScope.new(account: @account, organization: @organization).projects.exists?(id: project.id)
      end

      def permitted_run?(run, project_id)
        return false unless run && run.requester == @account && run.puck.organization_id == @organization.id
        # Delegated team work needs its own mandate and chain checks (CYRA-1486).
        return false if run.puck.team_role? && (run.parent_run_id || run.scope["parent_id"])
        # Serialize admission with suspension before locking the assignment (CYRA-1482).
        Team.where(organization: @organization).lock.find(run.puck.team_id) if run.puck.team_role?
        return false if run.stop_requested? || run.proposal_superseded? || run.status != "completed"
        return false unless run.scope["listed"] && Scope.snapshot(run).project_ids.include?(project_id)

        Policy.decide(@proposal, run.puck).decision != "deny"
      end

      # A missing lease is insufficient evidence of an idle worker. Stay on the existing path after triage starts.
      def available?(ticket)
        return false if ticket.project.paused? || ticket.status.category_done? || ticket.agent_lease
        return false if Projects::TestAccess::Requirement.missing?(ticket.project)
        mode = Ticketing::DependencyGuard.mode_for("triage")
        return false unless ticket.agent_workable? && ticket.unmet_dependencies(mode:).empty? && ticket.questions.blocking_open.empty?

        workflow = ticket.agent_workflow
        workflow && workflow.ready_execution_phase == "triage" && !workflow.launch_draft_pending? &&
          !workflow.attempts.exists? && !workflow.set_aside_at?
      end
    end
  end
end
