# frozen_string_literal: true

module Home
  module Approvals
    # What became of a request a link points to and the queue no longer has: who decided it and when. With more
    # than one person "somebody else already did" is the norm. CYRA-325
    #
    # A secret change is read from its RECORD; a review lives on the status of its ticket, so its decision is the
    # event in the history. Only inside the visible scopes: what I may not see looks like what never existed.
    class Settled < ApplicationService
      REVIEW_ACTIONS = %w[review_approved review_rejected].freeze

      # Written out, on the keys of Detail::KINDS: a spec compares the two. CYRA-801
      OUTCOME_BUILDERS = { "review" => :settled_review, "secret_change" => :settled_secret_change }.freeze

      # Every kind that ever had a card. The last two left with the machines, but their links are still around:
      # they answer like a request that is no longer in the queue. CYRA-1512
      KINDS = [ *Detail::KINDS, "agent_plan", "clarification" ].freeze

      Outcome = Data.define(:kind, :ticket, :actor_name, :at) do
        # Do we know when it was decided, or only that it is no longer in the queue?
        def documented? = at.present?
      end

      def initialize(account:, organization:, visible_projects:, visible_tickets:, key:)
        @account = account
        @organization = organization
        @visible_projects = visible_projects
        @visible_tickets = visible_tickets
        @kind, @id = key.to_s.split(":", 2)
      end

      # Like Detail, a made-up kind is nil.
      def call
        return nil unless KINDS.include?(@kind) && @id.present?

        builder = OUTCOME_BUILDERS[@kind]
        builder ? send(builder) : outcome
      end

      private

      def outcome(ticket: nil, actor_name: nil, at: nil) = Outcome.new(kind: @kind, ticket:, actor_name:, at:)

      def settled_review
        ticket = @visible_tickets.includes(:project, :status).find_by(id: @id)
        return outcome if ticket.nil?

        event = ::Ticketing::Event.where(ticket_id: ticket.id, action: REVIEW_ACTIONS).order(created_at: :desc).first
        outcome(ticket:, actor_name: event&.actor_name, at: event&.created_at)
      end

      def settled_secret_change
        request = ::Secrets::ChangeRequest.includes(:decided_by, :project).find_by(id: @id)
        return outcome if request.nil? || !@visible_projects.exists?(id: request.project_id)

        outcome(actor_name: request.decided_by&.name, at: request.decided_at)
      end
    end
  end
end
