# frozen_string_literal: true

module Ticketing
  module Tidy
    # Closes one ticket of a probable duplicate pair as a one-ticket BulkChange (same guards, same undo),
    # then links it to its twin through LinkTickets, with the history on both. CYRA-1149
    class CloseDuplicate < ApplicationService
      def initialize(organization:, actor:, tickets:, ticket:, twin:, allowed:, true_actor: nil)
        @organization = organization
        @actor = actor
        @true_actor = true_actor
        @tickets = tickets
        @ticket = ticket
        @twin = twin
        @allowed = allowed
      end

      def call
        if !@allowed.call(@twin) || @ticket.id == @twin.id || @ticket.project_id != @twin.project_id
          return Result.err(AppError.new(I18n.t("member.tickets.tidy.errors.invalid_pair"), code: "R422-TICKET-037"))
        end

        result = BulkChange.call(organization: @organization, actor: @actor, true_actor: @true_actor,
                                 tickets: @tickets, ticket_ids: [ @ticket.id ], kind: "duplicate",
                                 allowed: @allowed)
        return result if result.err? || result.value.changed.zero?

        LinkTickets.call(ticket: @ticket, targets: [ @twin ], kind: "duplicate", actor: @actor,
                         true_actor: @true_actor)
        result
      end
    end
  end
end
