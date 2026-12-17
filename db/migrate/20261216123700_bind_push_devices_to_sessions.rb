# frozen_string_literal: true

# Old registrations cannot prove which session they belong to. They remain dormant until re-registration.
class BindPushDevicesToSessions < ActiveRecord::Migration[8.1]
  def change
    add_reference :push_devices, :api_token, type: :uuid, foreign_key: { to_table: :accounts_api_tokens, on_delete: :nullify }
  end
end
