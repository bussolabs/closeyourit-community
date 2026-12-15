# frozen_string_literal: true

module Ai
  # Frees the tokens a dead process left reserved (CYRA-1125). A call releases its reservation in an
  # `ensure`, but a process killed mid-call (deploy, out of memory) never runs it, and the tokens
  # would stay set aside until the month ends: the key or the organization stops early for nothing.
  #
  # Each open reservation is its own Ai::TokenReservation row, beaten while its call runs: only the
  # rows silent for TokenReservation::STALE_AFTER are freed, one by one, so a long stream keeps its
  # reservation and a busy counter still gets back what a dead call left on it.
  class ReleaseStaleReservationsJob < ApplicationJob
    queue_as :maintenance
    limits_concurrency to: 1, key: "periodic", duration: 5.minutes, on_conflict: :discard

    def perform
      freed = TokenReservation.release_stale
      Rails.logger.warn("[Ai::ReleaseStaleReservationsJob] freed #{freed} reservations left by dead calls") if freed.positive?
    end
  end
end
