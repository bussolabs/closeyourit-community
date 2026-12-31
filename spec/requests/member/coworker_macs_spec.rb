# frozen_string_literal: true

require "rails_helper"

RSpec.describe "Local Mac recovery", type: :request do
  let(:organization) { create(:organization) }
  let(:passphrase) { SecureRandom.hex(16) + "Aa1!" }
  let(:account) { create(:account, password: passphrase, password_confirmation: passphrase) }
  let(:manager) { create(:membership, account:, organization:, role: :owner) }
  let(:former) { create(:account) }
  let!(:device) do
    Coworkers::Device.macs.create!(organization:, account: former, token_digest: Coworkers::Device.digest(SecureRandom.hex(32)),
                                    name: "Puckies · Mac", last_seen_at: 20.minutes.ago)
  end

  around do |example|
    previous = ENV["COWORKERS_ENABLED"]
    ENV["COWORKERS_ENABLED"] = "true"
    example.run
  ensure
    ENV["COWORKERS_ENABLED"] = previous
  end

  before do
    manager
    post login_path, params: { email: account.email, password: passphrase }
  end

  it "lets a manager revoke a former member's Mac even with no visible Puck" do
    get member_coworkers_path
    expect(response.body).to include("coworkers-empty", "coworkers-mac-confirm", device.id.first(8))
    expect(response.body).not_to include(device.token_digest)
    delete member_coworker_mac_path(device), params: { confirm: "1" }
    expect(response).to redirect_to(member_coworkers_path)
    expect(device.reload.revoked_at).to be_present
  end

  it "refuses an unconfirmed request" do
    delete member_coworker_mac_path(device)
    expect(response).to have_http_status(:unprocessable_content)
    expect(device.reload.revoked_at).to be_nil
  end

  it "never revokes a different organization's Mac or a terminal" do
    device.update!(organization: create(:organization))
    terminal, = Coworkers::Device.issue(organization:, account:, name: "Terminal")
    delete member_coworker_mac_path(device), params: { confirm: "1" }
    expect(response).to have_http_status(:not_found)
    delete member_coworker_mac_path(terminal), params: { confirm: "1" }
    expect(response).to have_http_status(:not_found)
    expect(device.reload.revoked_at).to be_nil
    expect(terminal.reload.revoked_at).to be_nil
  end

  it "hides the pairing and refuses a revocation by a different member" do
    manager.update!(role: :member)
    get member_coworkers_path
    expect(response.body).not_to include("coworkers-mac-confirm")
    delete member_coworker_mac_path(device), params: { confirm: "1" }
    expect(response).to have_http_status(:not_found)
    expect(device.reload.revoked_at).to be_nil
  end
end
