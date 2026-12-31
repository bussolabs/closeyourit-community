# frozen_string_literal: true

module Ticketing
  class ReleaseResponse < ApplicationRecord
    ANSWERS = %w[resolved unresolved used].freeze
    belongs_to :account, class_name: "Accounts::Account"
    belongs_to :ticket, class_name: "Ticketing::Ticket"
    validates :answer, inclusion: { in: ANSWERS }

    def self.available_at(ticket, account)
      return unless account.human? && ticket.reporter_id == account.id

      at = ticket.agent_workflow&.verified_deployment_at
      at if at && (at...(at + 30.days)).cover?(Time.current)
    end
  end
end
