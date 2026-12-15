# frozen_string_literal: true

require "rails_helper"

RSpec.describe Github::Client, "pull request lifecycle" do
  subject(:client) { described_class.new(app_id: "42", private_key: OpenSSL::PKey::RSA.new(2048).to_pem) }

  before { allow(client).to receive(:installation_token).with(123).and_return("test-token") }

  it "reads the live proposal before the caller decides its state" do
    stub_request(:get, "https://api.github.com/repos/org/repo/pulls/7")
      .to_return(body: { state: "open", merged: false }.to_json)
    expect(client.pull_request(123, "org/repo", 7)).to include("state" => "open", "merged" => false)
  end

  it "changes only the proposal state and never removes the head ref" do
    %w[closed open].each do |state|
      request = stub_request(:patch, "https://api.github.com/repos/org/repo/pulls/7")
                .with(body: { state: }.to_json).to_return(body: { state: }.to_json)
      expect(client.update_pull_request_state(123, "org/repo", 7, state:)).to eq("state" => state)
      expect(request).to have_been_requested.once
    end
    expect(a_request(:delete, %r{api.github.com/repos/org/repo/git/refs})).not_to have_been_made
  end

  it "finds an operation marker beyond the first page and does not repeat its comment" do
    stub_request(:get, "https://api.github.com/repos/org/repo/issues/7/comments?per_page=100&page=1")
      .to_return(body: Array.new(100) { { body: "Earlier comment" } }.to_json)
    stub_request(:get, "https://api.github.com/repos/org/repo/issues/7/comments?per_page=100&page=2")
      .to_return(body: [ { body: "Stop <!-- operation:123 -->" } ].to_json)
    client.comment_pull_request_once(123, "org/repo", 7, marker: "<!-- operation:123 -->", body: "Stop")
    expect(a_request(:post, "https://api.github.com/repos/org/repo/issues/7/comments")).not_to have_been_made
  end

  it "writes the operation marker with the cancellation explanation" do
    stub_request(:get, "https://api.github.com/repos/org/repo/issues/7/comments?per_page=100&page=1")
      .to_return(body: "[]")
    request = stub_request(:post, "https://api.github.com/repos/org/repo/issues/7/comments")
              .with(body: JSON.generate(body: "Stop\n\n<!-- operation:123 -->")).to_return(body: "{}")
    client.comment_pull_request_once(123, "org/repo", 7, marker: "<!-- operation:123 -->", body: "Stop")
    expect(request).to have_been_requested.once
  end

  it "reads the latest state transition across pages" do
    stub_request(:get, "https://api.github.com/repos/org/repo/issues/7/events?per_page=100&page=1")
      .to_return(body: Array.new(100) { { id: 1, event: "closed" } }.to_json)
    stub_request(:get, "https://api.github.com/repos/org/repo/issues/7/events?per_page=100&page=2")
      .to_return(body: [ { id: 2, event: "reopened" }, { id: 3, event: "closed" } ].to_json)
    expect(client.pull_request_last_transition(123, "org/repo", 7)).to include("id" => 3, "event" => "closed")
  end

  it "identifies the configured app bot through authenticated app metadata" do
    stub_request(:get, "https://api.github.com/app").to_return(body: { slug: "automation" }.to_json)
    expect(client.app_bot_login).to eq("automation[bot]")
  end
end
