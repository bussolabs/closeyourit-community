# frozen_string_literal: true

module Home
  module Approvals
    # One card of the queue, found by its key "kind:uuid" and already past the permissions: when this account
    # has nothing to decide it returns nil and the controller answers 404, never 403. Records always come from
    # the visible scopes.
    #
    # Queue asks the same conditions in SQL; a spec keeps the two in step.
    #
    #   Home::Approvals::Detail.call(account:, organization:, visible_projects:, visible_tickets:,
    #                                key: "review:…") → Card | nil
    class Detail < ApplicationService
      include Rails.application.routes.url_helpers

      KINDS = %w[review secret_change].freeze

      # Written out, so a search finds the two methods: a new kind is one more line here. CYRA-801
      CARD_BUILDERS = { "review" => :review_card, "secret_change" => :secret_change_card }.freeze

      # `decisions` = the buttons this account may press on THIS card: the view decides nothing.
      # `report` = the current report of the ticket, the story of the work being judged. CYRA-557
      Card = Data.define(:kind, :key, :record, :ticket, :project, :report, :decisions, :url) do
        def can?(decision) = decisions.include?(decision)
        def ticket? = ticket.present?

        # The id of the record, so nobody else has to know how a key is made. CYRA-591
        def id = key.split(":", 2).last

        # The gate of a selection approved together; the queue's field of the same name only shows the checkbox.
        # CYRA-284
        def bulk_approvable? = can?(:approve)
      end

      # A whole selection with one read of its tickets instead of one per key, through the same builders and
      # scopes as #call. → { key => Card | nil }. CYRA-1048
      def self.call_many(account:, organization:, visible_projects:, visible_tickets:, keys:)
        preloaded = SelectionPreload.new(account:, organization:, visible_tickets:, keys:)
        keys.index_with do |key|
          new(account:, organization:, visible_projects:, visible_tickets:, key:, preloaded:).call
        end
      end

      def initialize(account:, organization:, visible_projects:, visible_tickets:, key:, preloaded: nil)
        @account = account
        @organization = organization
        @visible_projects = visible_projects
        @visible_tickets = visible_tickets
        @kind, @id = key.to_s.split(":", 2)
        @preloaded = preloaded
      end

      # A made-up kind is nil, a wrong address. The `fetch` speaks only when registry and KINDS differ: a bug to
      # see. CYRA-801
      def call
        return nil unless KINDS.include?(@kind) && @id.present?

        send(CARD_BUILDERS.fetch(@kind))
      end

      private

      # A ticket in a review status with me as reviewer, not closed yet (a status can be both). CYRA-316
      def review_card
        ticket = preloaded.ticket(@id)
        return nil unless ticket&.awaiting_review_by?(@account)

        card(kind: "review", record: ticket, ticket: ticket, report: ticket.current_work_report,
             decisions: review_decisions(ticket), url: member_ticket_path(ticket))
      end

      # The reviewer always reads the card, or could not hand it to who decides. Approve and reject also need
      # tickets.edit on the project, like the buttons of the ticket page.
      def review_decisions(ticket)
        preloaded.resolver.can?("tickets.edit", scope: ticket.project) ? %i[approve reject ask] : %i[ask]
      end

      # Who may decide on a secret (permission, four eyes, nothing disclosed) is known by the service.
      def secret_change_card
        pending = Secrets::ChangeRequests::Pending.new(account: @account, projects: @visible_projects)
        change_request = pending.requests.find { |request| request.id == @id }
        return nil if change_request.blank? || !pending.can_decide?(change_request)

        card(kind: "secret_change", record: change_request, project: change_request.project,
             decisions: %i[approve reject], url: member_vault_attention_path)
      end

      def card(kind:, record:, decisions:, url:, ticket: nil, project: nil, report: nil)
        Card.new(kind: kind, key: "#{kind}:#{@id}", record: record, ticket: ticket,
                 project: project || ticket&.project, report: report, decisions: decisions, url: url)
      end

      def preloaded
        @preloaded ||= SelectionPreload.new(account: @account, organization: @organization,
                                            visible_tickets: @visible_tickets, keys: [ "#{@kind}:#{@id}" ])
      end
    end
  end
end
