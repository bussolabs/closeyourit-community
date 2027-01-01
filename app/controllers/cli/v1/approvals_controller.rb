# frozen_string_literal: true

module Cli
  module V1
    # The approvals queue from the terminal (`cyi approvals`, CYRA-1184): list, read one card, decide,
    # defer to tomorrow. No logic of its own: the same Queue, Detail, Decide and Defer services as the
    # web page. A card that is not mine, or already decided, is 404 (Detail resolves it from the
    # visible scopes, anti-BOLA); each decision is authorized by its own domain service.
    class ApprovalsController < Cli::V1::BaseController
      # The states only the machines had. A script that still asks for one gets NO row: the page takes an unknown
      # state as no filter, and here that would hand over every card, to be decided by mistake. CYRA-1512
      GONE_STATES = %w[awaiting_approval awaiting_autopilot_approval review_blocked clarification].freeze

      before_action :set_card, only: %i[show defer]

      def index
        batch = ::Home::Approvals::Queue.call(**scope_args, include_paused: params[:include_paused] == "1",
                                                            state: params[:state], project: params[:project],
                                                            limit: Member::Home::ApprovalsController::BOARD_LIMIT)
        items = asks_for_machine_rows? ? [] : batch.items
        deferrals = live_deferrals.slice(*items.map(&:key))
        render_ok(ApprovalRowSerializer.new(items, params: { deferrals: deferrals }).serializable_hash,
                  meta: { total: batch.total, totals: batch.totals, deferred_count: deferrals.size })
      end

      # The phone's home screen widget refuses any other shape: `stalled` counted the stopped machines, and stays
      # as a zero. CYRA-1512
      def summary
        batch = ::Home::Approvals::Queue.call(**scope_args)
        render_ok({ awaiting: batch.awaiting_viewer, stalled: 0, last_finished: last_finished,
                    generated_at: Time.current.utc.iso8601 })
      end

      def show
        render_ok(ApprovalCardSerializer.new(@card).serializable_hash)
      end

      def decide
        result = ::Home::Approvals::Decide.call(**scope_args, key: card_key, decision: params[:decision],
                                                              text: params[:text], true_actor: Current.account)
        return render_result_error(result) if result.err?

        render_ok({ key: card_key, decision: params[:decision].to_s })
      end

      def defer
        result = ::Home::Deferrals::Defer.call(account: Current.account, organization: Current.organization,
                                               card_key: @card.key)
        return render_result_error(result) if result.err?

        render_ok({ key: @card.key, until_at: result.value.until_at })
      end

      private

      # Nor is there a row for one machine any more. CYRA-1512
      def asks_for_machine_rows? = params[:agent_id].present? || GONE_STATES.include?(params[:state])

      # The last review approved on a ticket I see. The organization is named so that its index by date serves the
      # query. CYRA-1512
      def last_finished
        event = ::Ticketing::Event.where(organization: Current.organization, action: "review_approved",
                                         ticket_id: visible_tickets.operational.select(:id))
                                  .order(created_at: :desc).first
        return unless event

        ticket = event.ticket
        { ticket: { id: ticket.id, code: ticket.code, title: ticket.title }, finished_at: event.created_at.utc.iso8601 }
      end

      def set_card
        @card = ::Home::Approvals::Detail.call(**scope_args, key: card_key)
        raise ActiveRecord::RecordNotFound if @card.nil?
      end

      def card_key = "#{params[:kind]}:#{params[:id]}"

      def live_deferrals
        ::Home::Deferral.live.where(account_id: Current.account.id, organization_id: Current.organization.id)
                        .pluck(:card_key, :until_at).to_h
      end

      def render_result_error(result)
        render_error(result.error.code, result.error.message, status: result.error.status, details: result.error.details)
      end

      def scope_args
        { account: Current.account, organization: Current.organization,
          visible_projects: visible_projects, visible_tickets: visible_tickets }
      end
    end
  end
end
