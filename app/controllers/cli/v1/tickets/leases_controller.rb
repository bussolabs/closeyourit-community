# frozen_string_literal: true

module Cli
  module V1
    module Tickets
      # Taking charge of a ticket for a while: POST takes it, PUT extends it, DELETE releases it. The same lease
      # as the button on the ticket page. Behind `tickets.assign`: it is an assignment with an end.
      class LeasesController < Cli::V1::BaseController
        include TicketLeaseOperations

        before_action :set_project!
        before_action :set_ticket

        def create
          return unless require_permission!("tickets.assign", scope: @project)

          result = ::Ticketing::Leases::Acquire.call(**lease_arguments, ttl_seconds:)
          return render_lease_error(result.error) if result.err?

          # 201 is a new taking, 200 the lease this account already holds.
          lease = result.value.lease
          result.value.fresh ? render_created(TicketLeaseSerializer.new(lease)) : render_lease(lease)
        end

        def update
          return unless require_permission!("tickets.assign", scope: @project)

          result = ::Ticketing::Leases::Renew.call(**lease_arguments, ttl_seconds:)
          return render_lease_error(result.error) if result.err?

          render_lease(result.value)
        end

        def destroy
          return unless require_permission!("tickets.assign", scope: @project)

          result = ::Ticketing::Leases::Release.call(**lease_arguments)
          return render_lease_error(result.error) if result.err?

          render_ok({ released: true })
        end

        private

        # Anti-BOLA: ticket dentro @project (già ristretto a visible_projects) → fuori scope = R404.
        def set_ticket
          @ticket = find_ticket!(@project, params[:ticket_id])
        end

        # A script that runs several works with one token names its own run, and that one wins.
        def lease_arguments
          run_id = params[:run_id].presence || lease_run_id(@ticket, Current.account, prefix: "cli")
          { ticket: @ticket, account: Current.account, run_id: }
        end

        def ttl_seconds
          raw = params[:ttl_seconds]
          return DEFAULT_LEASE_SECONDS if raw.blank?

          Integer(raw, exception: false) || raw
        end

        def render_lease(lease)
          render_ok(TicketLeaseSerializer.new(lease))
        end

        def render_lease_error(error)
          render_error(error.code, error.message, status: error.status, details: error.details)
        end
      end
    end
  end
end
