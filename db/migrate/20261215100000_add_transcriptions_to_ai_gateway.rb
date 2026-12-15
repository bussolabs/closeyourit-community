# frozen_string_literal: true

# CYRA-1206: each key counts its monthly audio transcriptions and may have an optional monthly cap on them.
# Additive only: existing months start from 0 and no key gets a cap until one is chosen.
class AddTranscriptionsToAiGateway < ActiveRecord::Migration[8.1]
  def change
    add_column :ai_gateway_usages, :transcriptions, :integer, default: 0, null: false
    add_column :ai_gateway_keys, :monthly_transcription_limit, :integer
  end
end
