# frozen_string_literal: true

module Ai
  # One reservation still open on a monthly counter (CYRA-1125): AiGateway::Usage for a key,
  # Ai::UsageMonth for an organization. The counter holds the sum the cap is checked against; this row
  # says which call holds which part of it, so nobody frees what another call holds.
  #
  # Opened in the transaction that takes the tokens, deleted in the transaction that gives them back.
  # A call that is still running beats every BEAT_EVERY while its answer streams; a row silent for
  # STALE_AFTER belongs to a process that died mid-call, and Ai::ReleaseStaleReservationsJob frees it.
  # Whoever deletes the row first gives its tokens back, once: a call closing after the sweep only adds
  # its usage, and never lowers the reservations taken since.
  class TokenReservation < ApplicationRecord
    self.table_name = "ai_token_reservations"

    COUNTERS = { "ai_gateway_usages" => "AiGateway::Usage", "ai_usage_months" => "Ai::UsageMonth" }.freeze
    # A live call is never silent past the read timeout (300 s): a blocking call fails there, a stream
    # beats on the first chunk after BEAT_EVERY. Six minutes is past the longest silence (30 s + 300 s),
    # and with the sweep every minute a dead call's tokens come back within seven.
    STALE_AFTER = 6.minutes
    BEAT_EVERY = 30.seconds

    validates :counter_table, inclusion: { in: COUNTERS.keys }
    validates :tokens, numericality: { only_integer: true, greater_than: 0 }

    class << self
      # The id of the new row, or nil when nothing is held. Call it inside the transaction of the
      # statement that took the tokens: both are kept, or neither.
      def open(counter_table:, counter_id:, tokens:, now:)
        return nil unless tokens.positive?

        create!(counter_table:, counter_id:, tokens:, heartbeat_at: now, created_at: now).id
      end

      # Deletes the row and yields the tokens it still held on the counter: all of them, or 0 when the
      # sweep freed them first. The counter update runs in the same transaction.
      def close(id, tokens)
        transaction do
          held = id && where(id:).delete_all == 1 ? tokens : 0
          yield held
        end
      end

      def beat(id, now) = where(id:).update_all(heartbeat_at: now)

      # The rows silent for STALE_AFTER, freed one by one. Returns how many were freed.
      def release_stale(now: Time.current)
        where(heartbeat_at: ...(now - STALE_AFTER)).find_each.count { |reservation| release_one(reservation) }
      end

      private

      def release_one(reservation)
        transaction do
          next false unless where(id: reservation.id).delete_all == 1

          COUNTERS.fetch(reservation.counter_table).constantize.where(id: reservation.counter_id)
                  .update_all([ "tokens_reserved = GREATEST(tokens_reserved - ?, 0)", reservation.tokens ])
          true
        end
      end
    end
  end
end
