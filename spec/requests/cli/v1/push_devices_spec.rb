# frozen_string_literal: true

require "rails_helper"

RSpec.describe "Cli::V1::PushDevices", type: :request do
  let(:account) { create(:account) }
  let(:organization) { create(:organization) }
  let(:secret) { Accounts::ApiTokens::Issue.call(account: account, organization: organization, name: "App").value[:secret] }
  let(:headers) { { "Authorization" => "Bearer #{secret}" } }

  before { create(:membership, account: account, organization: organization, role: :member) }

  it "registers an iPhone, lists it without its token and removes it at sign-out" do
    post "/cli/v1/push_devices", params: { platform: "ios", token: "apns-secret-token", name: "iPhone" },
                                 headers: headers, as: :json

    expect(response).to have_http_status(:created)
    id = response.parsed_body.dig("data", "id")
    expect(response.body).not_to include("apns-secret-token")

    get "/cli/v1/push_devices", headers: headers
    expect(response.parsed_body["data"]).to contain_exactly(include("id" => id, "platform" => "ios", "name" => "iPhone"))
    expect(response.body).not_to include("apns-secret-token")

    delete "/cli/v1/push_devices/#{id}", headers: headers
    expect(response).to have_http_status(:no_content)
    expect(PushNotifications::Device.exists?(id)).to be(false)
  end

  it "registers an Android phone from a development build" do
    post "/cli/v1/push_devices", params: { platform: "android", token: "fcm-token", sandbox: true },
                                 headers: headers, as: :json

    expect(response).to have_http_status(:created)
    expect(response.parsed_body["data"]).to include("platform" => "android", "sandbox" => true)
  end

  it "refuses an unknown system" do
    post "/cli/v1/push_devices", params: { platform: "symbian", token: "x" }, headers: headers, as: :json

    expect(response).to have_http_status(:unprocessable_content)
    expect(response.parsed_body.dig("error", "code")).to eq("R422-PUSH-001")
  end

  it "never shows or removes someone else's phone" do
    other = create(:push_device)

    get "/cli/v1/push_devices", headers: headers
    expect(response.parsed_body["data"]).to be_empty

    delete "/cli/v1/push_devices/#{other.id}", headers: headers
    expect(response).to have_http_status(:not_found)
    expect(PushNotifications::Device.exists?(other.id)).to be(true)
  end

  it "requires the sign-in" do
    get "/cli/v1/push_devices"

    expect(response).to have_http_status(:unauthorized)
  end

  it "does not let a previous login remove the same phone after a new sign-in" do
    another = create(:api_token, account:, organization:)
    device = create(:push_device, account:, api_token: another)
    get "/cli/v1/push_devices", headers: headers
    expect(response.parsed_body["data"]).to be_empty

    delete "/cli/v1/push_devices/#{device.id}", headers: headers
    expect(response).to have_http_status(:not_found)
    expect(device.reload.api_token_id).to eq(another.id)
  end
end
