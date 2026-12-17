# frozen_string_literal: true

require "rails_helper"

RSpec.describe PushNotifications::Device, type: :model do
  let(:account) { create(:account) }

  describe ".register" do
    it "stores the phone with its system and the delivery token encrypted" do
      device = described_class.register(account: account, platform: "ios", token: "abc123", name: "My iPhone")

      expect(device).to be_persisted
      expect(device).to have_attributes(platform: "ios", name: "My iPhone", sandbox: false, token: "abc123")
      raw = described_class.connection.select_value("SELECT token FROM push_devices WHERE id = '#{device.id}'")
      expect(raw).not_to include("abc123")
      expect(device.token_digest).to eq(Digest::SHA256.hexdigest("abc123"))
    end

    it "registering the same token twice keeps one phone, moved to whoever signed in last" do
      other = create(:account)
      first = described_class.register(account: account, platform: "android", token: "same")
      second = described_class.register(account: other, platform: "android", token: "same", sandbox: true)

      expect(second.id).to eq(first.id)
      expect(described_class.where(token_digest: described_class.digest("same")).pluck(:account_id)).to eq([ other.id ])
      expect(second.sandbox).to be(true)
    end

    it "refuses an unknown system or a missing token without raising" do
      expect(described_class.register(account: account, platform: "windows", token: "x").errors).to include(:platform)
      expect(described_class.register(account: account, platform: "ios", token: "").errors).to include(:token)
      expect(described_class.count).to eq(0)
    end
  end

  it "goes away with its account" do
    create(:push_device, account: account)

    expect { account.destroy! }.to change(described_class, :count).by(-1)
  end
end
