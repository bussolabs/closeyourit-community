# frozen_string_literal: true

class AddTokenUsageToAgentsAttempts < ActiveRecord::Migration[8.1]
  def change
    add_column :agents_attempts, :token_usage, :jsonb
  end
end
