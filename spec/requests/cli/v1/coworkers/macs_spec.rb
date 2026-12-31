# frozen_string_literal: true

require "rails_helper"

RSpec.describe "Mac pairing", type: :request do
  let(:organization) { create(:organization) }
  let(:account) { create(:account) }
  let(:owner) { session_for(account) }
  let(:device_token) { SecureRandom.hex(32) }
  let(:path) { "/cli/v1/coworkers/macs" }

  around do |example|
    previous = ENV["COWORKERS_ENABLED"]
    ENV["COWORKERS_ENABLED"] = "true"
    host! "127.0.0.1"
    example.run
  ensure
    ENV["COWORKERS_ENABLED"] = previous
  end

  def session_for(person, tenant = organization)
    role = tenant.memberships.exists?(role: :owner) ? :member : :owner
    create(:membership, account: person, organization: tenant, role:)
    grant = Accounts::ApiTokens::Issue.call(account: person, organization: tenant, name: "Mac").value
    { "Authorization" => "Bearer #{grant[:secret]}" }
  end

  def pair(headers: owner, token: device_token, **attrs)
    post path, params: { device_token: token, confirmed: true, expected_account_id: account.id,
                         expected_organization_id: organization.id, **attrs }, headers:, as: :json
    response.parsed_body["data"]
  end

  def contact(id, headers: owner, token: device_token)
    post "#{path}/#{id}/heartbeat", params: { device_token: token }, headers:, as: :json
  end

  def disconnect(id, headers: owner, token: device_token)
    delete "#{path}/#{id}", params: { device_token: token }, headers:, as: :json
  end

  it "pairs once after explicit consent and reports only a server timestamp" do
    data = pair(account_id: SecureRandom.uuid, organization_id: SecureRandom.uuid, last_seen_at: 4.days.from_now)
    expect(response).to have_http_status(:created)
    expect(data.keys).to match_array(%w[id name last_seen_at account_id organization_id])
    expect(data).to include("account_id" => account.id, "organization_id" => organization.id, "name" => "Puckies · Mac")
    expect(response.body).not_to include(device_token)
    device = Coworkers::Device.find(data.fetch("id"))
    expect(device.token_digest).not_to eq(device_token)
    expect(device).to be_online
    expect(Time.iso8601(data.fetch("last_seen_at"))).to be_within(1.second).of(device.last_seen_at)
    expect(pair.fetch("id")).to eq(device.id)
    expect(response).to have_http_status(:ok)
    travel 1.minute do
      expect(device.reload).not_to be_online
      contact(device.id)
      expect(response).to have_http_status(:ok)
      expect(device.reload).to be_online
    end
  end

  [ nil, "true", 1, false ].each do |value|
    it "rejects confirmation set to #{value.inspect}" do
      pair(confirmed: value)
      expect(response).to have_http_status(:unprocessable_content)
      expect(Coworkers::Device.count).to eq(0)
    end
  end

  [ nil, [], "abc", "A" * 64, "0" * 65 ].each_with_index do |value, index|
    it "rejects malformed device input #{index}" do
      pair(token: value)
      expect(response).to have_http_status(:unprocessable_content)
      expect(Coworkers::Device.count).to eq(0)
    end
  end

  it "rejects clients outside the local pilot" do
    pair(headers: {})
    expect(response).to have_http_status(:unauthorized)
    host! "www.example.com"
    pair
    expect(response).to have_http_status(:not_found)
    expect(response.parsed_body.dig("error", "code")).to eq("R404-COWORKERS-001")
    host! "127.0.0.1"
    ENV["COWORKERS_ENABLED"] = "false"
    pair
    expect(response).to have_http_status(:not_found)
    expect(Coworkers::Device.count).to eq(0)
  end

  %i[account organization].each do |boundary|
    it "prevents access by a different #{boundary}" do
      id = pair.fetch("id")
      headers = boundary == :account ? session_for(create(:account)) : session_for(account, create(:organization))
      contact(id, headers:)
      expect(response).to have_http_status(:not_found)
      disconnect(id, headers:)
      expect(response).to have_http_status(:not_found)
      pair(headers:)
      expect(response).to have_http_status(:forbidden)
      expect(Coworkers::Device.live.sole.id).to eq(id)
    end
  end

  it "refuses pairing by a service account or a member without management permission" do
    owner
    service = create(:account, :service)
    member = create(:account)
    pair(headers: session_for(service), expected_account_id: service.id)
    expect(response).to have_http_status(:forbidden)
    pair(headers: session_for(member), expected_account_id: member.id)
    expect(response).to have_http_status(:forbidden)
    expect(Coworkers::Device.count).to eq(0)
  end

  it "rejects a changed identity before creating a pairing" do
    pair(expected_account_id: SecureRandom.uuid)
    expect(response).to have_http_status(:forbidden)
    pair(expected_organization_id: SecureRandom.uuid)
    expect(response).to have_http_status(:forbidden)
    expect(Coworkers::Device.count).to eq(0)
  end

  it "stops reporting presence after management rights are lost but permits disconnection" do
    id = pair.fetch("id")
    seen = Coworkers::Device.find(id).last_seen_at
    organization.memberships.find_by!(account:).update!(role: :member)
    contact(id)
    expect(response).to have_http_status(:forbidden)
    expect(Coworkers::Device.find(id).last_seen_at).to eq(seen)
    disconnect(id)
    expect(response).to have_http_status(:no_content)
  end

  it "blocks another device even for the same person" do
    id = pair.fetch("id")
    contact(id, token: SecureRandom.hex(32))
    expect(response).to have_http_status(:not_found)
    pair(token: SecureRandom.hex(32))
    expect(response).to have_http_status(:conflict)
    expect(Coworkers::Device.live.sole.id).to eq(id)
  end

  it "replaces the same person's Mac when asked, and never somebody else's" do
    first = pair.fetch("id")
    second = pair(token: SecureRandom.hex(32), replace: true).fetch("id")
    expect(response).to have_http_status(:created)
    expect(Coworkers::Device.live.sole.id).to eq(second)
    contact(first)
    expect(response).to have_http_status(:not_found)
    other = create(:account)
    pair(headers: session_for(other).tap { organization.memberships.find_by!(account: other).update!(role: :admin) },
         token: SecureRandom.hex(32), replace: true, expected_account_id: other.id)
    expect(Coworkers::Device.live.sole.id).to eq(second)
  end

  it "never reactivates a disconnected installation, including after a lost response" do
    id = pair.fetch("id")
    disconnect(id)
    expect(response).to have_http_status(:no_content)
    disconnect(id)
    expect(response).to have_http_status(:no_content)
    contact(id)
    expect(response).to have_http_status(:not_found)
    pair
    expect(response).to have_http_status(:not_found)
    replacement = pair(token: SecureRandom.hex(32))
    expect(replacement.fetch("id")).not_to eq(id)
    contact(id)
    expect(response).to have_http_status(:not_found)
    expect(Coworkers::Device.live.sole.id).to eq(replacement.fetch("id"))
  end

  it "isolates terminal calls and refuses a heartbeat after a web revocation" do
    id = pair.fetch("id")
    device = Coworkers::Device.find(id)
    expect(Coworkers::Device.terminals).not_to include(device)
    post "/cli/v1/coworkers/devices/#{id}/poll", params: { device_token: }, headers: owner, as: :json
    expect(response).to have_http_status(:unauthorized)
    seen = device.last_seen_at
    device.update!(revoked_at: Time.current)
    contact(id)
    expect(response).to have_http_status(:not_found)
    expect(response.parsed_body.dig("error", "code")).to eq("R404-COWORKERS-010")
    expect(device.reload.last_seen_at).to eq(seen)
  end
end
