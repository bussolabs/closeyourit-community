# frozen_string_literal: true

module Ticketing
  # Nothing is decided any more on a closed ticket, from whatever page or command (CYRA-630). For the services
  # that decide on `@ticket`: they ask before anything else, and again under its lock.
  module ConcludedGuard
    private

    def concluded_ticket? = @ticket.status.category_done?

    def concluded_ticket
      Result.err(AppError.new(I18n.t("member.home.actions.ticket_concluded"), code: "R409-WORKFLOW-013", status: :conflict))
    end
  end
end
