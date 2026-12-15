# frozen_string_literal: true

module Ticketing
  module TeamHolds
    # In-app only, once per recipient and hold, for current people who can see the project. CYRA-1310
    class Notify < ApplicationService
      EVENT_TYPE = :ticket_team_hold_hit

      def initialize(ticket:, workflow:, customer:, fingerprint: Guard.fingerprint(workflow))
        @ticket = ticket
        @workflow = workflow
        @customer = customer
        @fingerprint = fingerprint
        @organization = ticket.project.organization
      end

      def call
        Result.ok(recipients.sum { |account| deliver_to(account) })
      end

      private

      def recipients
        memberships = Connections::Membership.where(organization: @organization).where.not(role: :customer)
        ids = memberships.where(role: %i[admin owner])
                         .or(memberships.where(account_id: @ticket.assignee_id)).select(:account_id)
        Accounts::Account.where(id: ids, kind: :human).select do |account|
          Authorization::VisibleScope.new(account:, organization: @organization).projects.exists?(@ticket.project_id)
        end
      end

      def deliver_to(account)
        content = I18n.with_locale(account.effective_locale) do
          Ticketing::Notifications::Content.team_hold_hit(ticket: @ticket, customer: @customer)
        end
        result = Ticketing::Notifications::Deliver.in_app(
          account:, ticket: @ticket, organization: @organization, event_type: EVENT_TYPE, content:,
          dedup_key: "team_hold:#{@workflow.id}:#{@fingerprint}:#{account.id}:in_app"
        )
        result.ok? ? 1 : 0
      end
    end
  end
end
