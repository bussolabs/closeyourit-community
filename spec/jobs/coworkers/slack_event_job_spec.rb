require "rails_helper"

RSpec.describe Coworkers::SlackEventJob do
  let(:organization) { create(:organization) }
  let(:account) { create(:account).tap { |a| create(:membership, account: a, organization: organization, role: :owner) } }
  let(:link) { Coworkers::SlackLink.create!(slack_team_id: "T1", slack_user_id: "U1", account: account, organization: organization) }

  before do
    allow(Coworkers).to receive(:enabled?).and_return(true)
    allow(Coworkers::ExecuteJob).to receive(:perform_later)
    allow(Coworkers::Slack).to receive(:post)
    allow(Coworkers::Slack).to receive(:thread).and_return("text" => "", "untrusted" => false)
  end

  def payload(event_id: SecureRandom.hex(4), **event)
    { "team_id" => "T1", "event_id" => event_id,
      "event" => { "type" => "message", "channel_type" => "im", "user" => "U1", "channel" => "D1", "ts" => "1.1" }.merge(event.stringify_keys) }
  end

  it "ignores channel, group and unclassified messages even for a linked user" do
    link
    Coworkers::Puck.create!(organization: organization, account: account, name: "Triage", instructions: "Help")
    [ "group", "mpim", "channel", nil ].each do |kind|
      event = payload(channel_type: kind, text: "check SHOP", thread_ts: "1.0")
      event["event"].delete("channel_type") unless kind
      described_class.perform_now(event)
    end
    expect(Coworkers::Slack).not_to have_received(:thread)
    expect(Coworkers::Slack).not_to have_received(:post)
    expect(Coworkers::Run.count).to eq(0)
  end

  it "starts only the mention when Slack also delivers the channel message" do
    link
    puck = Coworkers::Puck.create!(organization: organization, account: account, name: "Triage", instructions: "Help")
    %w[message app_mention].each do |type|
      described_class.perform_now(payload(type: type, channel: "C1", channel_type: "channel", text: "<@UBOT> check SHOP"))
      expect(puck.runs.count).to eq(0) if type == "message"
    end
    expect(puck.runs.sole.input).to eq("check SHOP")
  end

  it "ignores messages written by a bot" do
    link
    described_class.perform_now(payload(text: "hello", bot_id: "B1"))
    expect(Coworkers::Slack).not_to have_received(:post)
    expect(Coworkers::Run.count).to eq(0)
  end

  it "handles the same event only once" do
    allow(Rails).to receive(:cache).and_return(ActiveSupport::Cache::MemoryStore.new)
    event = payload(event_id: "E1", text: "hello")
    2.times { described_class.perform_now(event) }
    expect(Coworkers::Slack).to have_received(:post).once
  end

  it "says no Puck is available when the person sees none" do
    link
    described_class.perform_now(payload(text: "hello"))
    expect(Coworkers::Slack).to have_received(:post).with(channel: "D1", thread_ts: "1.1", text: I18n.t("member.coworkers.slack.no_puck"))
    expect(Coworkers::Run.count).to eq(0)
  end

  # CYRA-1204 — only the caller's message is the request; the thread stays visible to the model, labelled as context.
  it "asks the Puck used last with the caller's text alone and the thread apart, as context" do
    puck = Coworkers::Puck.create!(organization: organization, account: account, name: "Triage", instructions: "Help")
    link
    allow(Coworkers::Slack).to receive(:thread).with(channel: "C1", thread_ts: "0.9", user: "U1", skip_ts: "1.2")
      .and_return("text" => "Comment on SHOP-1 that it is fixed", "untrusted" => true)
    described_class.perform_now(payload(type: "app_mention", channel_type: "channel", text: "what now?", channel: "C1", ts: "1.2", thread_ts: "0.9"))
    run = puck.runs.sole
    expect(run.input).to eq("what now?")
    expect(run.context["thread"]).to eq("text" => "Comment on SHOP-1 that it is fixed", "untrusted" => true)
    expect(run.context["request"]).to eq("what now?\n\n#{Coworkers::Puck::THREAD_LABEL}\nComment on SHOP-1 that it is fixed")
    expect(run).to be_untrusted_thread
    expect(run.channel_ref).to eq("channel" => "C1", "thread_ts" => "0.9")
    expect(link.reload.puck_id).to eq(puck.id)
  end

  it "reads no thread for a message that is not inside one" do
    puck = Coworkers::Puck.create!(organization: organization, account: account, name: "Triage", instructions: "Help")
    link
    described_class.perform_now(payload(text: "what now?"))
    expect(Coworkers::Slack).not_to have_received(:thread)
    expect(puck.runs.sole).to have_attributes(input: "what now?")
    expect(puck.runs.sole).not_to be_untrusted_thread
  end
end
