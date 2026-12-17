# frozen_string_literal: true

require "rails_helper"

RSpec.describe PushNotifications::Apns do
  let(:device) { create(:push_device, token: "a" * 64) }
  let(:message) { PushNotifications::Message.ticket(kind: "work_finished", ticket: create(:ticket)) }
  let(:key) { OpenSSL::PKey::EC.generate("prime256v1").to_pem }
  let(:response) { PushNotifications::Http2Post::Response }

  around do |example|
    names = %w[APNS_TEAM_ID APNS_KEY_ID APNS_BUNDLE_ID APNS_PRIVATE_KEY]
    saved = names.index_with { |name| ENV.fetch(name, nil) }
    ENV.update("APNS_TEAM_ID" => "TEAM123456", "APNS_KEY_ID" => "KEY1234567", "APNS_BUNDLE_ID" => "it.closeyour.app",
               "APNS_PRIVATE_KEY" => key)
    example.run
  ensure
    saved.each { |name, value| value.nil? ? ENV.delete(name) : ENV[name] = value }
  end

  it "posts the payload to the production host, signed with an ES256 token" do
    request = nil
    allow(PushNotifications::Http2Post).to receive(:call) do |**options|
      request = options
      response.new(status: 200, body: "")
    end

    expect(described_class.call(device: device, message: message)).to eq(:sent)
    expect(request).to include(host: "api.push.apple.com", path: "/3/device/#{"a" * 64}")
    expect(request[:headers]).to include("apns-topic" => "it.closeyour.app", "apns-push-type" => "alert", "apns-priority" => "10")
    expect(request[:headers]["authorization"]).to start_with("bearer ey")
    expect(JSON.parse(request[:body])["aps"]).to have_key("alert")
  end

  it "signs a token Apple can verify with the public half of the key" do
    token = described_class.provider_token(now: 2.hours.from_now)
    header, claims, signature = token.split(".")
    raw = Base64.urlsafe_decode64(signature)
    der = OpenSSL::ASN1::Sequence.new([ OpenSSL::ASN1::Integer.new(OpenSSL::BN.new(raw[0, 32], 2)),
                                        OpenSSL::ASN1::Integer.new(OpenSSL::BN.new(raw[32, 32], 2)) ]).to_der

    expect(JSON.parse(Base64.urlsafe_decode64(header))).to eq("alg" => "ES256", "kid" => "KEY1234567")
    expect(JSON.parse(Base64.urlsafe_decode64(claims))).to include("iss" => "TEAM123456")
    expect(OpenSSL::PKey.read(key).verify(OpenSSL::Digest.new("SHA256"), der, "#{header}.#{claims}")).to be(true)
  end

  it "uses the sandbox host for a development build and background type for an invisible message" do
    device.update!(sandbox: true)
    silent = PushNotifications::Message.withdraw_question(question: create(:ticket_question, :from_agent))
    allow(PushNotifications::Http2Post).to receive(:call).and_return(response.new(status: 200, body: ""))

    described_class.call(device: device, message: silent)

    expect(PushNotifications::Http2Post).to have_received(:call)
      .with(hash_including(host: "api.sandbox.push.apple.com",
                           headers: hash_including("apns-push-type" => "background", "apns-priority" => "5")))
  end

  it "reports a phone Apple does not know any more as gone" do
    allow(PushNotifications::Http2Post).to receive(:call).and_return(response.new(status: 410, body: '{"reason":"Unregistered"}'))

    expect(described_class.call(device: device, message: message)).to eq(:gone)
  end

  it "keeps the phone when Apple refuses for a reason that is not about the phone" do
    allow(PushNotifications::Http2Post).to receive(:call).and_return(response.new(status: 400, body: '{"reason":"DeviceTokenNotForTopic"}'))

    expect(described_class.call(device: device, message: message)).to eq(:failed)
  end

  it "fails without raising when Apple cannot be reached" do
    allow(PushNotifications::Http2Post).to receive(:call).and_raise(PushNotifications::Http2Post::Error, "timeout")

    expect(described_class.call(device: device, message: message)).to eq(:failed)
  end

  it "fails without calling Apple when the keys are missing" do
    ENV.delete("APNS_PRIVATE_KEY")
    allow(PushNotifications::Http2Post).to receive(:call)

    expect(described_class.call(device: device, message: message)).to eq(:failed)
    expect(PushNotifications::Http2Post).not_to have_received(:call)
  end
end
