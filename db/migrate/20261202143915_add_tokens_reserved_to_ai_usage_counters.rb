# frozen_string_literal: true

# Tokens set aside by requests still running (CYRA-1125): a burst of requests near the monthly cap
# reserves its maximum before reaching the model, so the cap holds. Kept apart from the real counts,
# which stay the ones people see.
class AddTokensReservedToAiUsageCounters < ActiveRecord::Migration[8.1]
  def change
    add_column :ai_gateway_usages, :tokens_reserved, :bigint, null: false, default: 0
    add_column :ai_usage_months, :tokens_reserved, :bigint, null: false, default: 0
  end
end
