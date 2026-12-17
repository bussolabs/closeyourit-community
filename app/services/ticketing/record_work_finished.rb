# frozen_string_literal: true

module Ticketing
  # The work on a ticket is finished (CYRA-1137): one timeline row, then — after the real commit,
  # never on a rollback — the notice to everyone following the ticket. Called inside the transaction
  # that closes the work; `via` says how it closed (release_observed, marked_released).
  class RecordWorkFinished < ApplicationService
    def self.notify_after_commit(event)
      ActiveRecord.after_all_transactions_commit { Ticketing::NotifyJob.perform_later(event_id: event.id) }
    end

    def initialize(ticket:, via:, actor: nil)
      @ticket = ticket
      @via = via
      @actor = actor
    end

    def call
      event = Ticketing::RecordActivity.call(ticket: @ticket, action: "work_finished", actor: @actor,
                                             data: { via: @via })
      self.class.notify_after_commit(event)
      event
    end
  end
end
