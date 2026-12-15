# frozen_string_literal: true

module Ai
  # The monthly token cap of an organization (CYRA-914). Before each call to the model the most it
  # can cost is reserved (CYRA-1125), in one statement that adds the reservation only while spent +
  # reserved stays within the cap: a burst of concurrent calls cannot pass it together. After the
  # answer the real usage replaces the reservation, on the month it was taken in; a failed call
  # frees it. The cap comes from Ai::Configuration#monthly_token_cap; nil means no cap: nothing is
  # reserved and the usage is counted as before. Calls made outside an organization (health checks,
  # platform jobs) are neither checked nor counted.
  module TokenBudget
    EXHAUSTED_CODE = "R402-AI-002"

    # One reservation, closed once: `settle` with the real usage, `release` when the call failed.
    # The second call does nothing, so an `ensure` can always release. Its Ai::TokenReservation row
    # (`hold`) is beaten while a stream runs, so the sweep of dead calls leaves it alone.
    class Reservation
      attr_reader :organization_id, :month, :tokens, :hold

      def initialize(organization_id:, month:, tokens:, hold: nil, now: Time.current)
        @organization_id = organization_id
        @month = month
        @tokens = tokens
        @hold = hold
        @beaten_at = now
        @closed = false
      end

      def settle(used)
        TokenBudget.settle(self, used.to_i) unless close!
      end

      def release
        TokenBudget.release(self) unless close!
      end

      # The call is still running: written at most once every BEAT_EVERY.
      def beat(now: Time.current)
        return if @closed || hold.nil? || now - @beaten_at < Ai::TokenReservation::BEAT_EVERY

        @beaten_at = now
        Ai::TokenReservation.beat(hold, now)
      rescue ActiveRecord::ActiveRecordError => e
        Rails.logger.error("[Ai::TokenBudget] reservation not beaten for #{organization_id}: #{e.class}")
      end

      private

      # True when it was already closed.
      def close!
        closed = @closed
        @closed = true
        closed
      end
    end

    module_function

    # A negative reservation would lower tokens_reserved for every concurrent call: refused as a bug.
    def reserve!(organization_id, tokens, now: Time.current)
      raise ArgumentError, "a reservation is a whole number of tokens, never negative" unless tokens.is_a?(Integer) && tokens >= 0

      month = now.to_date.beginning_of_month
      cap = organization_id && Ai::Configuration.for_id(organization_id).monthly_token_cap
      return Reservation.new(organization_id:, month:, tokens: 0) if cap.nil?

      hold = tokens <= cap ? take(organization_id, month, tokens, cap, now) : false
      if hold == false
        raise Ai::Llm::Client::Error.new(I18n.t("ai.token_cap_reached"), code: EXHAUSTED_CODE, status: :payment_required)
      end

      Reservation.new(organization_id:, month:, tokens:, hold:, now:)
    end

    def settle(reservation, used)
      return if reservation.organization_id.nil?
      return record(reservation.organization_id, used, month: reservation.month) if reservation.tokens.zero?

      if used > reservation.tokens
        Rails.logger.warn("[Ai::TokenBudget] usage above reservation organization=#{reservation.organization_id} " \
                          "reserved=#{reservation.tokens} used=#{used}")
      end
      close(reservation) do |held|
        update(reservation, [ "tokens = tokens + ?, tokens_reserved = GREATEST(tokens_reserved - ?, 0), updated_at = ?",
                              used, held, Time.current ])
      end
    end

    def release(reservation)
      return if reservation.organization_id.nil? || reservation.tokens.zero?

      close(reservation) do |held|
        update(reservation, [ "tokens_reserved = GREATEST(tokens_reserved - ?, 0), updated_at = ?", held, Time.current ]) if held.positive?
      end
    end

    def record(organization_id, tokens, month: Time.current.to_date.beginning_of_month)
      return if organization_id.nil? || tokens.to_i <= 0

      now = Time.current
      Ai::UsageMonth.upsert({ organization_id:, month:, tokens: tokens.to_i, created_at: now, updated_at: now },
                            unique_by: %i[organization_id month],
                            on_duplicate: Arel.sql("tokens = ai_usage_months.tokens + EXCLUDED.tokens, updated_at = EXCLUDED.updated_at"))
    rescue ActiveRecord::ActiveRecordError => e
      # The provider already answered: losing one count is better than losing the answer.
      Rails.logger.error("[Ai::TokenBudget] usage not recorded for #{organization_id}: #{e.class}")
    end

    # What was really spent this month; reservations of calls still running are not in it.
    def spent(organization_id)
      Ai::UsageMonth.where(organization_id:, month: Time.current.to_date.beginning_of_month).pick(:tokens).to_i
    end

    def reserved(organization_id)
      Ai::UsageMonth.where(organization_id:, month: Time.current.to_date.beginning_of_month).pick(:tokens_reserved).to_i
    end

    # The id of the reservation row (nil for zero tokens), or false when the cap has no room.
    def take(organization_id, month, tokens, cap, now)
      sql = Ai::UsageMonth.sanitize_sql_array([ <<~SQL.squish, organization_id, month, tokens, now, now, cap ])
        INSERT INTO ai_usage_months (organization_id, month, tokens, tokens_reserved, created_at, updated_at)
        VALUES (?, ?, 0, ?, ?, ?)
        ON CONFLICT (organization_id, month) DO UPDATE SET
          tokens_reserved = ai_usage_months.tokens_reserved + EXCLUDED.tokens_reserved, updated_at = EXCLUDED.updated_at
        WHERE ai_usage_months.tokens + ai_usage_months.tokens_reserved + EXCLUDED.tokens_reserved <= ?
        RETURNING id
      SQL
      Ai::UsageMonth.transaction do
        rows = Ai::UsageMonth.connection.exec_query(sql, "Ai::TokenBudget").rows
        next false if rows.empty?

        Ai::TokenReservation.open(counter_table: Ai::UsageMonth.table_name, counter_id: rows.first.first, tokens:, now:)
      end
    end

    # Only the tokens the row still holds come back: none when the sweep freed them first. A failed
    # update rolls the row back with it, and the sweep frees it later.
    def close(reservation, &)
      Ai::TokenReservation.close(reservation.hold, reservation.tokens, &)
    rescue ActiveRecord::ActiveRecordError => e
      Rails.logger.error("[Ai::TokenBudget] reservation not closed for #{reservation.organization_id}: #{e.class}")
    end

    def update(reservation, assignments)
      Ai::UsageMonth.where(organization_id: reservation.organization_id, month: reservation.month).update_all(assignments)
    end
  end
end
