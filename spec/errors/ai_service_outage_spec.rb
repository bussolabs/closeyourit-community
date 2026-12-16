# frozen_string_literal: true

require "rails_helper"

RSpec.describe AiServiceOutage do
  def matches?(error) = described_class === error # rubocop:disable Style/CaseEquality

  it "requires an explicit transport classification, never a code or message heuristic" do
    %w[R502-LLM-001 R503-LLM-001 R504-LLM-001 R429-LLM-001 R502-AI-001].each do |code|
      expect(matches?(AppError.new("upstream (503)", code: code))).to be(false)
    end
    expect(matches?(NoMethodError.new)).to be(false)
    expect(matches?(Net::ReadTimeout.new)).to be(false)
  end

  it "preserves organization and service through conversion" do
    Current.set(organization: create(:organization)) do
      error = Ai::Embedding::Client::Unavailable.new("timeout", code: "R504-AI-001")
      converted = error.to_app_error
      expect(matches?(converted)).to be(true)
      expect(converted.organization_key).to eq(Current.organization.id)
      expect(converted.service).to eq("embedding")
      expect(TransientFailure === converted).to be(true) # rubocop:disable Style/CaseEquality
    end
  end

  it "leaves credentials, malformed answers and length limits outside the category" do
    %w[R502-LLM-002 R502-LLM-006 R502-LLM-005 R502-AI-002 R502-AI-003 R504-LLM-002].each do |code|
      expect(matches?(Ai::Llm::Client::Error.new("failure", code: code))).to be(false)
    end
  end

  it "classifies HTTP failures before their public codes become ambiguous" do
    client = Ai::Llm::Client.new(api_key: "test", base_url: "https://llm.test/v1", model: "test")
    [ 408, 429, 500, 502, 503, 504 ].each do |status|
      expect(matches?(client.send(:error_for, status))).to be(true)
    end
    [ 400, 401, 402, 403, 404, 413, 422 ].each do |status|
      expect(matches?(client.send(:error_for, status))).to be(false)
    end
  end
end
