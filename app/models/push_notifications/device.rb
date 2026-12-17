# frozen_string_literal: true

module PushNotifications
  # A person's phone with the app installed (CYRA-1137): where phone notifications go. The delivery
  # token is stored encrypted; its digest finds the same phone again when the app registers it twice.
  class Device < ApplicationRecord
    self.table_name = "push_devices"
    NAME_MAX = 80

    belongs_to :account, class_name: "Accounts::Account"
    belongs_to :api_token, class_name: "Accounts::ApiToken", optional: true

    def self.active_for(account:, organization_id:)
      return none unless organization_id && Connections::Membership.exists?(account_id: account.id, organization_id:)

      sessions = Accounts::ApiToken.active.where(account_id: account.id, organization_id:)
      where(account_id: account.id, api_token_id: sessions.select(:id))
    end

    enum :platform, { ios: 0, android: 1 }, prefix: :platform, validate: true
    encrypts :token

    validates :token, presence: true, length: { maximum: 4096 }
    validates :name, length: { maximum: NAME_MAX }

    before_validation { self.token_digest = self.class.digest(token) if token.present? }

    def self.digest(token) = Digest::SHA256.hexdigest(token.to_s)

    # Upsert on the token: a phone signed in by someone else moves to them, never stays on both.
    # Returns the device; its `errors` say whether it was saved.
    def self.register(account:, platform:, token:, name: nil, sandbox: false, api_token: nil)
      device = token.present? ? find_or_initialize_by(token_digest: digest(token)) : new
      device.assign_attributes(account:, api_token:, platform: platform.to_s, token: token.to_s,
                               name: name.to_s.strip.first(NAME_MAX).presence, sandbox: sandbox == true,
                               last_registered_at: Time.current)
      device.save
      device
    end
  end
end
