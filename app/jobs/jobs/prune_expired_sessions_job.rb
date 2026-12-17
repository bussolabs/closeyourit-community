# frozen_string_literal: true

module Jobs
  # Nightly prune of web sessions past their absolute expiry or idle timeout (CYRA-1234). Such a
  # session is already refused at sign-in; without this the row stays until its owner comes back.
  class PruneExpiredSessionsJob < ApplicationJob
    queue_as :batch

    def perform
      now = Time.current
      ::Accounts::Session
        .where(expires_at: ...now)
        .or(::Accounts::Session.where(last_active_at: ...(now - Accounts::Constants::SESSION_IDLE_TIMEOUT)))
        .in_batches(&:delete_all)
    end
  end
end
