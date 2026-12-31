# frozen_string_literal: true

module Coworkers
  module Assignments
    # Local operator entry point. No tool registration, notification, job or implicit approval.
    class Prepare < ApplicationService
      VALID_FOR = 24.hours

      def initialize(organization:, account:, run_id:, ticket_id:, check: nil)
        @check = check
        @organization = organization
        @account = account
        @run_id = run_id
        @ticket_id = ticket_id
      end

      def call
        return Route.conflict unless valid_request?

        ApplicationRecord.transaction do
          run = Run.joins(:puck).where(account: @account, coworkers_puckies: { organization_id: @organization.id })
                   .lock("FOR UPDATE OF coworkers_runs").find(@run_id)
          next Route.conflict unless Preview.eligible?(run) && run.status == "completed"

          ticket = locked_ticket
          next Route.conflict if ticket.execution_claim_id? || Assignment.open_work.exists?(ticket_id: ticket.id)

          proposal = pending(run, ticket)
          next Route.conflict unless proposal
          route = Route.new(proposal:, account: @account, organization: @organization)
          next Route.conflict unless route.valid?(ticket, ticket.execution_version)

          proposal.save! if proposal.new_record?
          Result.ok(Preview.receipt(proposal))
        end
      rescue ActiveRecord::RecordNotFound
        Route.conflict
      end

      private

      def valid_request?
        Rails.env.local? && !Coworkers.remote? && @account&.human? && @organization &&
          @run_id.is_a?(String) && @ticket_id.is_a?(String) && (@check.nil? || @check == Preview::BUNDLE)
      end

      def locked_ticket
        visible = Authorization::VisibleScope.new(account: @account, organization: @organization)
        project_id = visible.tickets.where(id: @ticket_id).pick(:project_id)
        project = @organization.projects.lock("FOR SHARE").find(project_id)
        project.tickets.lock.find(@ticket_id)
      end

      def pending(run, ticket)
        now = Agents::Leases::Clock.current
        payload = Preview.payload(run:, ticket:, version: ticket.execution_version, expires_at: (now + VALID_FOR).iso8601(6), check: @check)
        return unless payload

        candidates = run.action_proposals.where(organization: @organization, account: @account, kind: :start_agent_work,
                                                origin: "user", status: :pending)
        # Parallel preparations share the run lock. An identical request preserves the first deadline.
        existing = candidates.where("payload @> ?::jsonb", payload.except("expires_at").to_json).detect do |item|
          item.payload.except("expires_at") == payload.except("expires_at") &&
            Route.new(proposal: item, account: @account, organization: @organization).expires_at&.after?(now)
        end
        existing || run.action_proposals.build(organization: @organization, account: @account, kind: :start_agent_work, payload:)
      end
    end
  end
end
