# frozen_string_literal: true

# CYRA-1137 — the phone channel: a personal switch for the whole channel and one per notice it
# carries, plus the Apple and Google keys saved from Valhalla like the Telegram bot token.
class AddPushChannelSettings < ActiveRecord::Migration[8.1]
  def change
    change_table :alerting_preferences, bulk: true do |t|
      t.boolean :push_enabled, default: true, null: false
      t.boolean :push_questions_enabled, default: true, null: false
      t.boolean :push_work_finished_enabled, default: true, null: false
    end

    change_table :settings_global, bulk: true do |t|
      t.string :apns_team_id
      t.string :apns_key_id
      t.string :apns_bundle_id
      t.text :apns_private_key
      t.text :fcm_service_account
    end
  end
end
