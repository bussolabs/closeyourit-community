# frozen_string_literal: true

require "rails_helper"

RSpec.describe PushNotifications::Fcm do
  let(:device) { create(:push_device, :android, token: "fcm-abc") }
  let(:message) { PushNotifications::Message.ticket(kind: "work_finished", ticket: create(:ticket)) }
  let(:service_account) do
    { "project_id" => "closeyourit-app", "client_email" => "push@closeyourit-app.iam.gserviceaccount.com",
      "private_key" => OpenSSL::PKey::RSA.generate(2048).to_pem }.to_json
  end
  let(:send_url) { "https://fcm.googleapis.com/v1/projects/closeyourit-app/messages:send" }

  around do |example|
    saved = ENV.fetch("FCM_SERVICE_ACCOUNT", nil)
    ENV["FCM_SERVICE_ACCOUNT"] = service_account
    example.run
  ensure
    saved.nil? ? ENV.delete("FCM_SERVICE_ACCOUNT") : ENV["FCM_SERVICE_ACCOUNT"] = saved
  end

  before do
    stub_request(:post, "https://oauth2.googleapis.com/token")
      .to_return(status: 200, body: { access_token: "ya29.token", expires_in: 3599 }.to_json)
  end

  it "sends the message with the service account's access token" do
    sent = stub_request(:post, send_url)
             .with(headers: { "Authorization" => "Bearer ya29.token" }) { |request| JSON.parse(request.body).dig("message", "token") == "fcm-abc" }
             .to_return(status: 200, body: "{}")

    expect(described_class.call(device: device, message: message)).to eq(:sent)
    expect(sent).to have_been_requested
  end

  it "reports a token Google no longer knows as gone" do
    body = { error: { status: "NOT_FOUND", details: [ { errorCode: "UNREGISTERED" } ] } }.to_json
    stub_request(:post, send_url).to_return(status: 404, body: body)

    expect(described_class.call(device: device, message: message)).to eq(:gone)
  end

  it "keeps the phone when Google refuses for another reason" do
    stub_request(:post, send_url).to_return(status: 403, body: { error: { status: "PERMISSION_DENIED" } }.to_json)

    expect(described_class.call(device: device, message: message)).to eq(:failed)
  end

  it "fails without raising when the service account is missing or unreadable" do
    ENV["FCM_SERVICE_ACCOUNT"] = "not json"

    expect(described_class.call(device: device, message: message)).to eq(:failed)
  end
end
