# frozen_string_literal: true

class MacPairingSerializer < ApplicationSerializer
  attributes :id, :name, :account_id, :organization_id
  attribute(:last_seen_at) { |device| device.last_seen_at.utc.iso8601(6) }
end
