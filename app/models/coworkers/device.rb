module Coworkers
  # A person's computer connected with `cyi puck connect` (CYRA-1029). Only the token's digest is stored.
  class Device < ApplicationRecord
    self.table_name = "coworkers_devices"
    ONLINE_FOR = 30.seconds

    belongs_to :account, class_name: "Accounts::Account"
    belongs_to :organization, class_name: "Organizations::Organization"
    has_many :calls, class_name: "Coworkers::DeviceCall", dependent: :delete_all
    validates :name, presence: true, length: { maximum: 80 }

    scope :live, -> { where(revoked_at: nil) }
    scope :terminals, -> { where(purpose: "terminal") }
    scope :macs, -> { where(purpose: "mac") }

    # Managers need to recover the organization's only slot even if the original person has left.
    def self.recoverable_macs(account:, organization:)
      return none unless Rails.env.local? && account&.human?
      return none unless Connections::Membership.internal_actor?(account:, organization:)

      devices = macs.live.where(organization:)
      return devices if Authorization::Resolver.new(account:, organization:).can?("organization.manage")

      devices.where(account:)
    end

    def self.issue(account:, organization:, name:)
      secret = "cyi_d_#{SecureRandom.base58(40)}"
      device = create!(account: account, organization: organization, name: name, token_digest: digest(secret))
      [ device, secret ]
    end

    def self.digest(secret) = Digest::SHA256.hexdigest(secret.to_s)
    def self.authenticate(secret)
      terminals.live.find_by(token_digest: digest(secret)) if secret.to_s.start_with?("cyi_d_")
    end

    def online? = revoked_at.nil? && last_seen_at.present? && last_seen_at > ONLINE_FOR.ago
  end
end
