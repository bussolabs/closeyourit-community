# frozen_string_literal: true

class CreateAiGatewayTranscriptionReservations < ActiveRecord::Migration[8.1]
  def change
    create_table :ai_gateway_transcription_reservations, id: :uuid do |t|
      t.references :key, type: :uuid, null: false, index: false, foreign_key: { to_table: :ai_gateway_keys, on_delete: :cascade }
      t.date :month, null: false
      t.datetime :expires_at, null: false
      t.index [ :key_id, :month ]
      t.index :expires_at
    end
  end
end
