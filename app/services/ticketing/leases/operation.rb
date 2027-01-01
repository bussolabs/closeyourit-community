# frozen_string_literal: true

module Ticketing
  module Leases
    # What taking charge of a ticket, keeping it and giving it back share. The ticket's row puts them in line,
    # and only the database's clock says whether a lease still runs.
    class Operation < ApplicationService
      TTL_SECONDS = 1..30.days.to_i
      MAX_RUN_ID_LENGTH = 255

      def initialize(ticket:, account:, run_id:, ttl_seconds: nil)
        @ticket = ticket
        @account = account
        @run_id = run_id
        @ttl_seconds = ttl_seconds
      end

      private

      def with_ticket_lease(timed: false)
        return refused(:not_a_member, "R403-LEASE-002", :forbidden) unless member?
        return invalid(:run_id) unless @run_id.is_a?(String) && @run_id.present? && @run_id.length <= MAX_RUN_ID_LENGTH
        return invalid(:ttl_seconds) if timed && !(@ttl_seconds.is_a?(Integer) && TTL_SECONDS.cover?(@ttl_seconds))

        ApplicationRecord.transaction do
          @ticket.lock!
          yield Ticketing::Lease.find_by(ticket: @ticket), DatabaseClock.current
        end
      rescue ActiveRecord::RecordNotFound
        refused(:ticket_missing, "R404-LEASE-001", :not_found)
      end

      def member?
        Connections::Membership.exists?(organization_id: @ticket.project.organization_id, account_id: @account.id)
      end

      def mine?(lease) = lease.account_id == @account.id && lease.run_id == @run_id

      # A ticket given to the Puckies is theirs; a manual one is for people, not for a service account.
      def open_to_account?
        case @ticket.execution_destination
        when "puckies" then false
        when "manual" then @account.human?
        else true
        end
      end

      def invalid(field)
        refused(:invalid, "R422-LEASE-001", :unprocessable_content, { field => [ I18n.t("errors.messages.invalid") ] })
      end

      def missing = refused(:missing, "R404-LEASE-002", :not_found)

      # The empty keys belonged to the machines: the scripts that read this answer still find them.
      def held(lease)
        refused(:held, "R409-LEASE-001", :conflict,
                { holder: { ticket: @ticket.code, host_id: nil, account_id: lease.account_id,
                            held_by: { kind: :account, id: lease.account_id, name: lease.account.name },
                            run_id: lease.run_id, agent: nil, execution_phase: nil, expires_at: lease.expires_at } })
      end

      def refused(key, code, status, details = nil)
        Result.err(AppError.new(I18n.t("member.tickets.lease.errors.#{key}"), code:, status:, details:))
      end
    end
  end
end
