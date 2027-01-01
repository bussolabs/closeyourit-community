# frozen_string_literal: true

module Member
  module Tickets
    # Taking charge of a ticket from its page, with the same lease as the CLI. It never blocks a write: whoever
    # does not hold the ticket sees the notice and can still work on it (CYRA-292).
    class LeasesController < Member::BaseController
      include TicketLeaseOperations

      before_action :set_ticket
      before_action -> { require_permission!("tickets.assign", scope: @ticket.project) }

      def create
        result = ::Ticketing::Leases::Acquire.call(**lease_arguments, ttl_seconds: DEFAULT_LEASE_SECONDS)

        redirect_back fallback_location: member_ticket_path(@ticket),
                      **feedback(result, success: t("member.tickets.lease.taken"))
      end

      def destroy
        result = ::Ticketing::Leases::Release.call(**lease_arguments)

        redirect_back fallback_location: member_ticket_path(@ticket),
                      **feedback(result, success: t("member.tickets.lease.released"))
      end

      private

      def lease_arguments
        { ticket: @ticket, account: Current.account, run_id: lease_run_id(@ticket, Current.account, prefix: "web") }
      end

      # Il messaggio d'errore che conta è il 409: dice chi tiene il ticket, così chi ha premuto sa a
      # chi rivolgersi invece di leggere un codice.
      def feedback(result, success:)
        return { notice: success } if result.ok?

        { alert: conflict_message(result.error) || result.error.message }
      end

      def conflict_message(error)
        holder = error.details&.dig(:holder)
        return unless holder

        # format: :short e non :time_only — quest'ultimo non esiste, e un TTL di 8 ore può scavallare
        # la mezzanotte: la sola ora sarebbe ambigua. :short è dichiarato in it.yml e fornito d'ufficio
        # da Rails in inglese.
        t("member.tickets.lease.held_by",
          name: holder.dig(:held_by, :name).presence || t("member.tickets.lease.unknown_holder"),
          time: l(holder[:expires_at].in_time_zone, format: :short))
      end

      # Anti-BOLA + scoping: ticket non visibile (o di altra org) → RecordNotFound (404).
      def set_ticket
        @ticket = visible.tickets.find(params[:ticket_id])
      end
    end
  end
end
