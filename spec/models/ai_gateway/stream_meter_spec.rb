# frozen_string_literal: true

require "rails_helper"

RSpec.describe AiGateway::StreamMeter do
  subject(:meter) { described_class.new(payload).tap(&:answered!) }

  let(:payload) { { "messages" => [ { "role" => "user", "content" => "12345" } ] } }

  def delta(text) = "data: #{ { choices: [ { delta: { content: text } } ] }.to_json }\n\n"

  it "rounds one token every 4 characters up" do
    expect([ 0, 1, 4, 5, 8 ].map { |chars| described_class.estimate(chars) }).to eq([ 0, 1, 1, 2, 2 ])
  end

  it "estimates the question from the text of its messages, parts included" do
    meter = described_class.new("messages" => [ { "content" => "1234" }, { "content" => [ { "type" => "text", "text" => "12345" }, { "type" => "image_url" } ] } ])
    meter.answered!

    expect(meter.usage_or_estimate).to eq("prompt_tokens" => 3, "completion_tokens" => 0)
  end

  it "reads an event only once its line is complete" do
    event = delta("abcdefgh")
    meter.delivered(event[0, 20])
    expect(meter.delivered_chars).to eq(0)

    meter.delivered(event[20..])
    expect(meter.delivered_chars).to eq(8)
  end

  it "reads the last line of a finished stream even without its newline" do
    meter.delivered(delta("abcd").chomp("\n\n"))
    meter.finish

    expect(meter.delivered_chars).to eq(4)
  end

  it "keeps the partial line bounded and goes on after an oversized one" do
    stub_const("AiGateway::StreamMeter::MAX_LINE_BYTES", 64)
    5.times { meter.delivered("data: #{"x" * 40}") }
    expect(meter.buffered_bytes).to be <= 64

    meter.delivered("\n\n#{delta("abcd")}")
    expect(meter.delivered_chars).to eq(4)
    expect(meter.buffered_bytes).to eq(0)
  end

  it "prefers the model server's usage to the estimate" do
    meter.delivered(delta("a" * 400))
    meter.delivered("data: #{ { choices: [], usage: { prompt_tokens: 7, completion_tokens: 2 } }.to_json }\n\n")

    expect(meter.usage_or_estimate).to eq("prompt_tokens" => 7, "completion_tokens" => 2)
  end

  it "estimates nothing for a request the model server did not accept" do
    meter = described_class.new(payload)
    meter.delivered(delta("abcd"))

    expect(meter.usage_or_estimate).to be_nil
  end

  it "ignores lines that are not answer events" do
    meter.delivered(": keep-alive\n\nevent: ping\ndata: [DONE]\n\ndata: {broken\n\n")

    expect(meter.delivered_chars).to eq(0)
    expect(meter.usage_or_estimate).to eq("prompt_tokens" => 2, "completion_tokens" => 0)
  end
end
