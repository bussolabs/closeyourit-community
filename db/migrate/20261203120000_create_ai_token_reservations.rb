# frozen_string_literal: true

# CYRA-1125 — each reservation still open on a monthly counter, one row per call. The counters only
# hold the sum, which cannot tell a dead call's tokens from a running one's: with a row each, the
# sweep frees only the calls that stopped beating, and a call closes only the tokens it still holds.
class CreateAiTokenReservations < ActiveRecord::Migration[8.1]
  def change
    create_table :ai_token_reservations, id: :uuid do |t|
      t.string :counter_table, null: false
      t.uuid :counter_id, null: false
      t.bigint :tokens, null: false
      t.datetime :heartbeat_at, null: false
      t.datetime :created_at, null: false
      t.index :heartbeat_at
      t.check_constraint "tokens > 0", name: "ai_token_reservations_tokens_positive"
    end
  end
end
