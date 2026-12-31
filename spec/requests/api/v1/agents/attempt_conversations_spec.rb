# frozen_string_literal: true

require "rails_helper"

RSpec.describe "Api::V1::Agents::AttemptConversations", type: :request do
  let(:organization) { create(:organization) }
  let(:registration) do
    Agents::Hosts::Register.call(
      organization:, fingerprint: SecureRandom.hex(12), hostname: "runner-1", platform: "linux", arch: "amd64"
    ).value
  end
  let(:host) { registration.fetch(:host) }
  let(:headers) { { "Authorization" => "Bearer #{registration.fetch(:secret)}" } }
  let(:workflow) { create(:agent_workflow, organization:, triage_started_at: Time.current) }
  let(:attempt) { create(:agent_attempt, workflow:, organization:, host:, phase: "triage", status: :running) }
  let(:path) { "/api/v1/agent_attempts/#{attempt.id}/conversation" }
  let(:messages) { [ { role: "user", text: "Check progress" }, { role: "tool", text: "Read" } ] }

  def send_snapshot(rows = messages)
    post path, params: { messages: rows, truncated: false }, headers:, as: :json
  end

  it "replaces the snapshot on retry without appending duplicate entries" do
    2.times { send_snapshot }
    expect(response).to have_http_status(:ok)
    expect(Agents::AttemptConversation.sole.messages).to eq(messages.map(&:stringify_keys))
    send_snapshot(messages + [ { role: "assistant", text: "Done" } ])
    expect(Agents::AttemptConversation.sole.messages.size).to eq(3)
  end

  it "redacts sensitive values on the server and marks omissions" do
    send_snapshot([ { role: "user", text: "password=example-value" } ])
    row = Agents::AttemptConversation.sole
    expect(row.messages.to_s).not_to include("example-value")
    expect(row.truncated).to be(true)
  end

  it "rejects other hosts and completed attempts" do
    other = create(:agent_attempt, organization:, phase: "triage", status: :running)
    post "/api/v1/agent_attempts/#{other.id}/conversation", params: { messages:, truncated: false }, headers:, as: :json
    expect(response).to have_http_status(:conflict)
    attempt.update!(status: :failed, finished_at: Time.current)
    send_snapshot
    expect(response).to have_http_status(:conflict)
  end

  it "requires a host token" do
    post path, params: { messages: }, as: :json
    expect(response).to have_http_status(:unauthorized)
  end

  it "does not disclose foreign attempts" do
    other = create(:agent_attempt, organization: create(:organization), phase: "triage", status: :running)
    post "/api/v1/agent_attempts/#{other.id}/conversation", params: { messages:, truncated: false }, headers:, as: :json
    expect(response).to have_http_status(:not_found)
  end

  [ [], [ nil ], [ { role: "other", text: "test" } ], [ { role: "tool", text: "a" * 8001 } ],
    [ { role: "tool", text: "Read" } ] * 501 ].each_with_index do |rows, index|
    it "rejects malformed or out-of-bounds batch #{index}" do
      send_snapshot(rows)
      expect(response).to have_http_status(:unprocessable_content)
    end
  end

  it "rejects excessive body size" do
    send_snapshot([ { role: "user", text: "a" * 8000 } ] * 700)
    expect(response).to have_http_status(:content_too_large)
    expect(Agents::AttemptConversation.count).to eq(0)
  end

  it "removes expired snapshots" do
    send_snapshot
    travel 29.days do
      expect(Agents::AttemptConversation.visible.count).to eq(1)
      Agents::PruneConversationsJob.perform_now
      expect(Agents::AttemptConversation.count).to eq(1)
    end
    travel 31.days do
      expect(Agents::AttemptConversation.visible).to be_empty
      Agents::PruneConversationsJob.perform_now
      expect(Agents::AttemptConversation.count).to eq(0)
    end
  end
end
