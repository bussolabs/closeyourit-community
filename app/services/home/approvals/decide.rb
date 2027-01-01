# frozen_string_literal: true

module Home
  module Approvals
    # Carries out one decision on a card, from the page, the home, a selection or the terminal. No domain logic
    # here: it picks the service of that kind of card. The gate was already applied by Detail, which finds the
    # card in the visible scopes: no card is a 404, not a 403. CYRA-262
    #
    #   Home::Approvals::Decide.call(account:, organization:, visible_projects:, visible_tickets:,
    #     key: "review:…", decision: :approve, text: "…") → Result
    class Decide < ApplicationService
      # The event that says "I asked for details": the words are in the comment, the fact is here. The queue reads
      # it to put the row in `waiting`. A person's button, so its name in the history never changes.
      ASK_ACTION = "clarification_requested"

      DECISIONS = %i[approve reject ask].freeze

      # Written out, so a search finds the three methods; a spec compares it with DECISIONS. CYRA-801
      DECISION_HANDLERS = { approve: :approve_on, reject: :reject_on, ask: :ask_on }.freeze

      # `broadcast_dependents: false` comes only from BulkApprove: with many cards in one request the boards of
      # the dependents are refreshed once for all of them, not once per card (N+1).
      # `target_status:` too: the review destination is read once for the whole selection. CYRA-1048
      def initialize(account:, organization:, visible_projects:, visible_tickets:, key:, decision:,
                     text: nil, true_actor: nil, card: nil, broadcast_dependents: true, target_status: nil)
        @account = account
        @organization = organization
        @visible_projects = visible_projects
        @visible_tickets = visible_tickets
        @key = key
        @decision = decision.to_s.to_sym
        @text = text.to_s.strip
        @true_actor = true_actor
        @card = card
        @broadcast_dependents = broadcast_dependents
        @target_status = target_status
      end

      def call
        return unknown_decision unless DECISIONS.include?(@decision)

        card = resolve_card
        return not_found if card.blank?
        return forbidden unless card.can?(@decision)

        # A made-up decision has already left above: the `fetch` speaks only when registry and DECISIONS
        # differ. CYRA-801
        send(DECISION_HANDLERS.fetch(@decision), card)
      end

      private

      # A card already found is taken as it is: BulkApprove got it from Detail, with the SAME visible scopes.
      # CYRA-284
      def resolve_card
        @card || Detail.call(account: @account, organization: @organization, visible_projects: @visible_projects,
                             visible_tickets: @visible_tickets, key: @key)
      end

      def approve_on(card)
        return Secrets::ChangeRequests::Approve.call(change_request: card.record, actor: @account) if
          card.kind == "secret_change"

        with_note(card) do
          Ticketing::ApproveReview.call(**review_args(card), broadcast_dependents: @broadcast_dependents,
                                                             target_status: @target_status)
        end
      end

      # The services refuse an empty reason too: stopping here gives the same words for both kinds.
      def reject_on(card)
        return missing_reason if @text.blank?
        return Secrets::ChangeRequests::Reject.call(change_request: card.record, actor: @account, reason: @text) if
          card.kind == "secret_change"

        Ticketing::RejectReview.call(**review_args(card), reason: @text)
      end

      # Asking changes no status: the question goes to the discussion of the ticket and the fact to its history.
      # The card stays, at the bottom, until somebody answers.
      #
      # No single transaction: Ticketing::AddComment notifies and broadcasts as already committed. If
      # RecordActivity fails the question is published anyway, without the "waiting" mark.
      def ask_on(card)
        return missing_text if @text.blank?

        result = add_comment(card)
        return result if result.err?

        Ticketing::RecordActivity.call(ticket: card.ticket, action: ASK_ACTION, actor: @account,
                                       true_actor: @true_actor, data: { comment_id: result.value.id })
        result
      end

      # The note of an approval is a comment on the ticket, written BEFORE deciding: when the note is refused
      # nothing is decided, so the only instruction given is never lost.
      def with_note(card)
        if @text.present?
          comment = add_comment(card)
          return comment if comment.err?
        end
        yield
      end

      def add_comment(card)
        Ticketing::AddComment.call(ticket: card.ticket, author: @account, params: { body: @text })
      end

      def review_args(card)
        { organization: @organization, ticket: card.ticket, actor: @account, true_actor: @true_actor }
      end

      def not_found
        Result.err(AppError.new(I18n.t("member.approvals.errors.not_found"),
                                code: "R404-APPROVAL-001", status: :not_found))
      end

      def forbidden
        Result.err(AppError.new(I18n.t("member.approvals.errors.forbidden"),
                                code: "R403-APPROVAL-001", status: :forbidden))
      end

      def unknown_decision
        Result.err(AppError.new(I18n.t("member.approvals.errors.unknown_decision"), code: "R422-APPROVAL-001"))
      end

      def missing_reason
        Result.err(AppError.new(I18n.t("member.approvals.errors.missing_reason"), code: "R422-APPROVAL-002"))
      end

      def missing_text
        Result.err(AppError.new(I18n.t("member.approvals.errors.missing_text"), code: "R422-APPROVAL-003"))
      end
    end
  end
end
