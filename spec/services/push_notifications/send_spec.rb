# frozen_string_literal: true

require "rails_helper"

RSpec.describe PushNotifications::Send do
  let(:account) { create(:account) }
  let(:ticket) { create(:ticket, organization: create(:organization)) }
  let(:message) { PushNotifications::Message.ticket(kind: "work_finished", ticket: ticket) }
  let(:session) { create(:api_token, account:, organization: ticket.project.organization) }

  it "never sends to a phone without an active sign-in" do
    create(:push_device, account:)
    expect(PushNotifications::Apns).not_to receive(:call)
    expect(described_class.call(account:, message:).error.code).to eq("R404-PUSH-001")
  end

  it "isolates devices of the same account across organizations" do
    session
    elsewhere = create(:api_token, account:)
    create(:push_device, account:, api_token: elsewhere)
    expect(PushNotifications::Apns).not_to receive(:call)
    expect(described_class.call(account:, message:).error.code).to eq("R404-PUSH-001")
  end

  it "does not send a withdrawal through a different organization" do
    question = create(:ticket_question, :from_agent, ticket:, organization: ticket.project.organization)
    withdrawal = PushNotifications::Message.withdraw_question(question:)
    elsewhere = create(:api_token, account:)
    create(:push_device, account:, api_token: elsewhere)
    device = create(:push_device, account:, api_token: session)
    expect(PushNotifications::Apns).to receive(:call).once.with(device:, message: withdrawal).and_return(:sent)
    expect(described_class.call(account:, message: withdrawal)).to be_ok
  end

  it "skips a revoked session even if the device has not been removed" do
    create(:push_device, account:, api_token: session)
    session.update!(revoked_at: Time.current)
    expect(PushNotifications::Apns).not_to receive(:call)
    expect(described_class.call(account:, message:).error.code).to eq("R404-PUSH-001")
  end

  it "skips an expired sign-in" do
    session.update!(expires_at: 5.minutes.from_now)
    create(:push_device, account:, api_token: session)
    travel 6.minutes do
      expect(PushNotifications::Apns).not_to receive(:call)
      expect(described_class.call(account:, message:).error.code).to eq("R404-PUSH-001")
    end
  end

  it "hands the message to Apple for an iPhone and to Google for an Android phone" do
    iphone = create(:push_device, account:, api_token: session)
    android = create(:push_device, :android, account:, api_token: session)
    allow(PushNotifications::Apns).to receive(:call).and_return(:sent)
    allow(PushNotifications::Fcm).to receive(:call).and_return(:sent)

    result = described_class.call(account: account, message: message)

    expect(result).to be_ok
    expect(result.value[:sent]).to eq(2)
    expect(PushNotifications::Apns).to have_received(:call).with(device: iphone, message: message)
    expect(PushNotifications::Fcm).to have_received(:call).with(device: android, message: message)
  end

  it "removes at once a phone Apple no longer knows" do
    gone = create(:push_device, account:, api_token: session)
    allow(PushNotifications::Apns).to receive(:call).and_return(:gone)

    result = described_class.call(account: account, message: message)

    expect(result).to be_err
    expect(PushNotifications::Device.exists?(gone.id)).to be(false)
  end

  it "keeps a phone whose delivery only failed" do
    kept = create(:push_device, account:, api_token: session)
    allow(PushNotifications::Apns).to receive(:call).and_return(:failed)

    expect(described_class.call(account: account, message: message).error.code).to eq("R502-PUSH-001")
    expect(PushNotifications::Device.exists?(kept.id)).to be(true)
  end

  it "says when the person has no phone" do
    expect(described_class.call(account: account, message: message).error.code).to eq("R404-PUSH-001")
  end

  it "refuses a message over the size limit before touching any phone" do
    create(:push_device, account:, api_token: session)
    allow(PushNotifications::Apns).to receive(:call)
    big = PushNotifications::Message.new(kind: "work_finished", title: "X", body: "y", data: { "x" => "a" * 3100 })

    expect(described_class.call(account: account, message: big).error.code).to eq("R422-PUSH-002")
    expect(PushNotifications::Apns).not_to have_received(:call)
  end

  it "logs the outcome counts and never the text" do
    create(:push_device, account:, api_token: session)
    allow(PushNotifications::Apns).to receive(:call).and_return(:sent)
    lines = []
    allow(Rails.logger).to receive(:info) { |line| lines << line }

    described_class.call(account: account, message: message)

    expect(lines.join).to include("sent=1", "kind=work_finished")
    expect(lines.join).not_to include(message.body, ticket.title)
  end
end
