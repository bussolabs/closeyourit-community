# frozen_string_literal: true

class AddSlackCredentialsToSettingsGlobal < ActiveRecord::Migration[8.1]
  def change
    change_table :settings_global do |table|
      table.text :slack_signing_secret
      table.text :slack_bot_token
      table.text :slack_user_token
    end
  end
end
