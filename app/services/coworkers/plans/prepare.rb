# frozen_string_literal: true

module Coworkers
  module Plans
    # A direct human request to prepare a decision, never an action available to a model.
    class Prepare < Operation
      private

      def perform
        reject(:invalid) unless uuid?(@options[:run_id]) && uuid?(@options[:ticket_id])
        scope = Terms.scope(check: @options[:check], folder: @options[:folder], writes: @options.fetch(:writes, []))
        reject(:invalid) unless scope

        @run = Run.where(account: @account, puck_id: @visible.coworker_puckies.personal.select(:id)).lock.find(@options[:run_id])
        reject(:missing) unless Assignments::Preview.eligible?(@run) && @run.status == "completed"

        project_id = @visible.tickets.where(id: @options[:ticket_id]).pick(:project_id)
        project = @organization.projects.lock("FOR SHARE").find(project_id)
        @ticket = project.tickets.lock.find(@options[:ticket_id])
        reject(:conflict) if @ticket.execution_claim_id? || Assignment.open_work.exists?(ticket_id: @ticket.id)

        @history = PlanBranch.where(ticket_id: @ticket.id)
        @previous = @history.where(account_id: @account.id).order(version: :desc).first
        now = Agents::Leases::Clock.current
        base = Assignments::Preview.payload(run: @run, ticket: @ticket, version: @ticket.execution_version,
                                             expires_at: (now + Assignments::Prepare::VALID_FOR).utc.iso8601(6), check: Terms::BUNDLE)
        reject(:missing) unless base && base["check_device_id"] == @device.id

        proposal = @run.action_proposals.build(id: SecureRandom.uuid, organization: @organization, account: @account,
                                                kind: :start_agent_work, payload: base)
        route = Assignments::Route.new(proposal:, account: @account, organization: @organization)
        reject(:stale) unless route.valid?(@ticket, @ticket.execution_version)

        base = base.merge("check" => scope.fetch("check"))
        terms = Terms.build(ticket: @ticket, run: @run, payload: base, scope:)
        reject(:invalid) unless terms
        terms.merge!(delegation) if @options.key?(:event_id) || @options.key?(:specialist_id)
        return @previous.snapshot if unchanged?(terms, base, now)

        record(proposal, terms, base)
      end

      def delegation
        reject(:invalid) unless @options[:check] == Terms::BUNDLE && !@run.untrusted_thread? && uuid?(@options[:specialist_id])
        request = Delegations::Mandate.new(account: @account, organization: @organization, device_id: @device.id, event_id: @options[:event_id])
        reject(:missing) unless request.ticket_id == @ticket.id && request.project_id == @ticket.project_id
        reject(:conflict) if Delegation.exists?(room_event_id: request.event.id)

        choice = request.choices.find { |path| path.specialist_id == @options[:specialist_id] }
        reject(:missing) unless choice
        choice.fields
      end

      def unchanged?(terms, base, now)
        return false unless @previous&.status == "pending" && @previous.expires_at > now &&
                            @previous.run_id == @run.id && @previous.device_id == @device.id
        return false unless @previous.terms.except("changes", "expires_at") == terms.except("expires_at")

        old = @previous.proposal
        old&.status_pending? && old.payload.except("expires_at", "plan_id", "plan_digest") == base.except("expires_at")
      end

      def record(proposal, terms, base)
        previous = @previous&.terms if @previous&.project_id == @ticket.project_id
        changes = previous ? (terms.keys | previous.keys).excluding("changes").select { |key| previous[key] != terms[key] } : []
        changes = changes.map { |key| key == "mandate" ? "delegation" : key }.uniq.sort
        @previous.update!(status: "superseded") if @previous&.status == "pending"
        branch = @history.build(id: SecureRandom.uuid, organization: @organization, account_id: @account.id, run_id: @run.id,
                                device_id: @device.id, project_id: @ticket.project_id, proposal_id: proposal.id,
                                status: "pending", terms: terms.merge("changes" => changes), version: @history.maximum(:version).to_i + 1,
                                expires_at: Time.iso8601(base["expires_at"]))
        branch.fingerprint = Terms.fingerprint(branch, base)
        proposal.payload = base.merge("plan_id" => branch.id, "plan_digest" => branch.fingerprint)
        proposal.save!
        branch.save!
        branch.snapshot
      end
    end
  end
end
