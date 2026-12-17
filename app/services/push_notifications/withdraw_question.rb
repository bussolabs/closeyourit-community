# frozen_string_literal: true

module PushNotifications
  # An agent's question was answered or withdrawn (CYRA-1137): an invisible message tells the phones
  # of whoever follows the ticket to remove its notification. It neither rings nor shows anything, and
  # goes out whatever the switches say: a notice already on a phone is cleared even after them.
  class WithdrawQuestion < ApplicationService
    def initialize(question:)
      @question = question
    end

    def call
      return Result.ok(0) unless @question.origin_agent?

      ticket = @question.ticket
      return Result.ok(0) if DevelopmentLab.organization?(ticket.project.organization)

      message = Message.withdraw_question(question: @question)
      Result.ok(recipients(ticket).count { |account| Send.call(account: account, message: message).ok? })
    end

    private

    # Followers plus who opened the ticket and who works on it, but only those with a phone.
    def recipients(ticket)
      ids = ticket.subscribers.pluck(:id) | [ ticket.reporter_id, ticket.assignee_id ].compact
      accounts = Accounts::Account.where(id: Device.where(account_id: ids).select(:account_id)).to_a
      visible = Ticketing::Notifications::Audience.call(ticket:, accounts:)
      return visible unless @question.audience_internal?

      # A silent withdrawal still carries the ticket code and question ID.
      internal = Connections::Membership.where(organization_id: ticket.project.organization_id, account_id: ids)
                                        .where.not(role: :customer).pluck(:account_id).to_set
      visible.select { |account| account.god? || internal.include?(account.id) }
    end
  end
end
