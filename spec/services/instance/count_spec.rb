# frozen_string_literal: true

require "rails_helper"

RSpec.describe Instance::Count, type: :service do
  around do |example|
    keys = %w[CLOSEYOURIT_SELF_HOSTED CLOSEYOURIT_COMMUNITY_COUNT APP_GIT_TAG]
    previous = keys.index_with { |key| ENV[key] }
    ENV["CLOSEYOURIT_SELF_HOSTED"] = "false"
    ENV.delete("CLOSEYOURIT_COMMUNITY_COUNT")
    ENV["APP_GIT_TAG"] = "v0.287.0"
    example.run
  ensure
    previous.each { |key, value| ENV[key] = value }
  end

  it "sends only an independent random identifier and the release once per UTC day" do
    ENV["CLOSEYOURIT_SELF_HOSTED"] = "true"
    messages = []
    2.times { described_class.call { |body| messages << body } }
    expect(messages.size).to eq(1)
    expect(messages.first).to match(installation: /\A[0-9a-f-]{36}\z/, version: "v0.287.0")
    expect(messages.first[:installation]).not_to eq(Settings::Global.instance.id)
    travel 1.day do
      described_class.call { |body| messages << body }
    end
    expect(messages.last).to eq(messages.first)
    expect(messages.size).to eq(2)
  end

  it "sends nothing on hosted servers, unknown builds or opted-out installations" do
    described_class.call { raise "Hosted server sent data" }
    ENV["CLOSEYOURIT_SELF_HOSTED"] = "true"
    ENV["CLOSEYOURIT_COMMUNITY_COUNT"] = "false"
    described_class.call { raise "Opted out server sent data" }
    ENV.delete("CLOSEYOURIT_COMMUNITY_COUNT")
    ENV["APP_GIT_TAG"] = "unknown"
    described_class.call { raise "Unknown build sent data" }
  end
end
