require "rails_helper"
require "aws-sdk-sns"

RSpec.describe "SES delivery notifications", type: :request do
  let(:topic) { "arn:aws:sns:eu-central-1:123456789012:dedicated-mail" }
  let(:mail) { { "messageId" => "mail-123", "source" => "noreply@notifications.closeyour.it", "destination" => [ "recipient@example.test" ] } }
  let(:verifier) { instance_double(Aws::SNS::MessageVerifier) }

  before do
    allow(ENV).to receive(:[]).and_call_original
    allow(ENV).to receive(:[]).with("SES_EVENTS_TOPIC_ARN").and_return(topic)
  end

  def envelope(kind = "Delivery")
    details = { "timestamp" => Time.current.iso8601, "bounceType" => "Permanent", "bounceSubType" => "Suppressed" }
    payload = { "eventType" => kind, "mail" => mail, kind.downcase_first => details }
    { "Type" => "Notification", "Message" => payload.to_json, "MessageId" => SecureRandom.uuid,
      "TopicArn" => topic, "Timestamp" => Time.current.iso8601, "SignatureVersion" => "2",
      "SigningCertURL" => "https://sns.eu-central-1.amazonaws.com/SimpleNotificationService-test", "Signature" => "unverified" }
  end

  def deliver(data)
    post "/ses/events", params: data.to_json, headers: { "CONTENT_TYPE" => "text/plain; charset=UTF-8" }
  end

  def accept_signed(data)
    allow(Aws::SNS::MessageVerifier).to receive(:new).and_return(verifier)
    allow(verifier).to receive(:authenticate!).with(data.to_json).and_return(true)
  end

  it "is disabled without a configured topic" do
    data = envelope
    allow(ENV).to receive(:[]).with("SES_EVENTS_TOPIC_ARN").and_return(nil)
    deliver(data)
    expect(response).to have_http_status(:not_found)
    expect(WebMock).not_to have_requested(:get, /.*/)
  end

  it "keeps authenticated delivery, bounce and complaint outcomes once without raw content" do
    %w[Delivery Bounce Complaint Reject DeliveryDelay].each do |kind|
      data = envelope(kind)
      accept_signed(data)
      2.times do
        deliver(data)
        expect(response).to have_http_status(:no_content)
      end
    end
    expect(Ses::Event.pluck(:outcome)).to contain_exactly("Delivery", "Bounce", "Complaint", "Reject", "DeliveryDelay")
    expect(Ses::Event.find_by!(outcome: "Bounce").reason).to eq("Suppressed")
    expect(Ses::Event.all.to_json).not_to match(/recipient|noreply|Signature/)
  end

  it "rejects invalid envelopes before any network access or automatic confirmation" do
    data = envelope
    [ { "TopicArn" => "#{topic}-other" }, { "SignatureVersion" => "1" },
      { "Type" => "SubscriptionConfirmation", "SubscribeURL" => "https://example.test/confirm" },
      { "SigningCertURL" => "https://example.test/test" }, { "SigningCertUrl" => "https://example.test/test" },
      { "Timestamp" => 1.day.from_now.iso8601 }, { "Message" => [] } ].each do |change|
      deliver(data.merge(change))
      expect(response).to have_http_status(:forbidden)
    end
    expect(WebMock).not_to have_requested(:get, /.*/)
  end

  it "rejects failed signature verification" do
    data = envelope
    allow(Aws::SNS::MessageVerifier).to receive(:new).and_return(verifier)
    expect(verifier).to receive(:authenticate!).with(data.to_json).and_raise(Aws::SNS::MessageVerifier::VerificationError)
    deliver(data)
    expect(response).to have_http_status(:forbidden)
    expect(Ses::Event.count).to eq(0)
  end

  it "uses the real SDK to refuse invalid certificate paths without a download" do
    deliver(envelope)
    expect(response).to have_http_status(:forbidden)
    expect(WebMock).not_to have_requested(:get, /.*/)
  end

  it "requests SNS retries on transient certificate lookup failures" do
    allow(Aws::SNS::MessageVerifier).to receive(:new).and_return(verifier)
    allow(verifier).to receive(:authenticate!) do
      raise Aws::SNS::MessageVerifier::VerificationError, cause: Net::OpenTimeout.new
    end
    deliver(envelope)
    expect(response).to have_http_status(:service_unavailable)
    expect(Ses::Event.count).to eq(0)
  end

  it "rejects oversized or malformed notifications" do
    deliver("x" * 513.kilobytes)
    expect(response.status).to eq(413)
    post "/ses/events", params: "{", headers: { "CONTENT_TYPE" => "text/plain" }
    expect(response).to have_http_status(:bad_request)
    expect(WebMock).not_to have_requested(:get, /.*/)
  end

  it "discards events for other senders" do
    mail["source"] = "noreply@other.example"
    data = envelope
    accept_signed(data)
    deliver(data)
    expect(response).to have_http_status(:no_content)
    expect(Ses::Event.count).to eq(0)
  end

  it "hides request bodies and query strings from Rails diagnostics" do
    app = lambda do |env|
      request = ActionDispatch::Request.new(env)
      expect(request.filtered_parameters).to eq("payload" => "[FILTERED]")
      expect(request.filtered_path).to eq("/ses/events?[FILTERED]")
    end
    Ingest::PrivateRequest.new(app).call(Rack::MockRequest.env_for("/ses/events?test=1"))
  end

  it "rejects invalid IDs and malformed timestamps before contacting the provider" do
    [ { "MessageId" => "invalid" }, { "Timestamp" => "yesterday" } ].each do |fields|
      deliver(envelope.merge(fields))
      expect(response).to have_http_status(:forbidden)
    end
    expect(WebMock).not_to have_requested(:get, /.*/)
  end

  it "requires a structured payload, mail identity and event details before persistence" do
    event = JSON.parse(envelope.fetch("Message"))
    [ [], event.merge("mail" => []), event.merge("mail" => mail.merge("messageId" => "")),
      event.merge("delivery" => "invalid") ].each do |invalid|
      expect { Ses::Notifications.send(:record, "Message" => invalid.to_json) }.to raise_error(ArgumentError)
    end
    expect(Ses::Event.count).to eq(0)
  end

  it "uses the notification time when delivery details have no timestamp" do
    data = envelope
    message = JSON.parse(data.fetch("Message")).merge("delivery" => {})
    Ses::Notifications.send(:record, data.merge("Message" => message.to_json))
    expect(Ses::Event.sole.occurred_at).to eq(Time.iso8601(data.fetch("Timestamp")))
  end
end
