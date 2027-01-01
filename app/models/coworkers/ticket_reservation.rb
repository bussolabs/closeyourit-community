# frozen_string_literal: true

module Coworkers
  # What a ticket given to the Puckies asks before it goes: held by a Puck it stays, until someone has checked
  # that the Mac stopped; only waiting, its assignment closes with it.
  module TicketReservation
    extend ActiveSupport::Concern

    included { before_destroy :keep_ticket_held_by_a_puck, prepend: true }

    private

    # Reads the locked row: the claim may have been granted after the caller loaded this ticket.
    def keep_ticket_held_by_a_puck
      claim, destination = self.class.lock.where(id:).pick(:execution_claim_id, :execution_destination)
      if claim
        errors.add(:base, I18n.t("member.assistant.proposals.errors.claim_unresolved"))
        throw :abort
      end

      Assignments::Ledger.close_waiting(id, "cancelled", "ticket_removed") if destination == "puckies"
    end
  end
end
