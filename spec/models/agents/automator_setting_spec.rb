# frozen_string_literal: true

require "rails_helper"

RSpec.describe Agents::AutomatorSetting do
  it "accepts only known engines" do
    expect(build(:agent_automator_setting, work_engine: "nobody")).to be_invalid
    expect(build(:agent_automator_setting, reviewer: "nobody")).to be_invalid
    expect(build(:agent_automator_setting, work_engine: "codex", reviewer: "codex")).to be_valid
  end

  # CYAU-228
  it "accepts OpenCode as reviewer" do
    expect(build(:agent_automator_setting, reviewer: "opencode", opencode_model: "anthropic/claude-sonnet-4.5")).to be_valid
  end

  # CYRA-1443 — on a local gateway the machine works with its own model, so no OpenRouter model is needed.
  it "accepts OpenCode as the work engine without an OpenRouter model" do
    expect(build(:agent_automator_setting, work_engine: "opencode", reviewer: "claude", opencode_model: nil)).to be_valid
  end

  # CYAU-228 — the OpenRouter model OpenCode reviews with.
  it "accepts an OpenRouter model id and refuses anything else" do
    expect(build(:agent_automator_setting, opencode_model: "anthropic/claude-sonnet-4.5")).to be_valid
    expect(build(:agent_automator_setting, opencode_model: "openai/gpt-oss-20b:free")).to be_valid
    expect(build(:agent_automator_setting, opencode_model: "no-provider")).to be_invalid
    expect(build(:agent_automator_setting, opencode_model: "a/b c")).to be_invalid
  end

  it "needs a model when the organization reviews with OpenCode" do
    expect(build(:agent_automator_setting, reviewer: "opencode", opencode_model: nil)).to be_invalid
  end

  it "keeps the model while a machine reviews with OpenCode on its own choice" do
    setting = create(:agent_automator_setting, opencode_model: "anthropic/claude-sonnet-4.5")
    create(:agent_host, organization: setting.organization, work_engine: "claude", reviewer: "opencode")

    expect(setting.update(opencode_model: "")).to be(false)
    expect(setting.errors).to include(:opencode_model)
  end

  it "keeps one choice per organization" do
    setting = create(:agent_automator_setting)

    expect(build(:agent_automator_setting, organization: setting.organization)).to be_invalid
  end

  describe ".for" do
    it "returns the organization's choice" do
      setting = create(:agent_automator_setting, work_engine: "codex", reviewer: "claude")

      expect(described_class.for(setting.organization)).to have_attributes(work_engine: "codex", reviewer: "claude")
    end

    it "falls back to Claude working and Codex reviewing when the organization never chose" do
      organization = create(:organization)

      expect(described_class.for(organization)).to have_attributes(work_engine: "claude", reviewer: "codex", persisted?: false)
    end
  end
  # CYAU-235 — the supporter has its own engine; Codex unless the organization chooses.
  it "gives the supporter its own engine, Codex by default" do
    expect(described_class.new.supporter).to eq("codex")
    expect(build(:agent_automator_setting, supporter: "claude")).to be_valid
    expect(build(:agent_automator_setting, supporter: "nobody")).to be_invalid
  end

  it "keeps the reserved topics as clean lines, at most 100 characters each" do
    setting = build(:agent_automator_setting, supporter_reserved_topics: "  stripe \n\nstripe\nPayPal")
    expect(setting.supporter_reserved_topic_list).to eq(%w[stripe paypal])
    expect(build(:agent_automator_setting, supporter_reserved_topics: "x" * 101)).to be_invalid
  end

  describe "council_mode" do
    it "defaults to off" do
      expect(described_class.new.council_mode).to eq("off")
    end

    it "rejects an unknown mode" do
      setting = build(:agent_automator_setting, council_mode: "sometimes")
      expect(setting).not_to be_valid
      expect(setting.errors[:council_mode]).to be_present
    end
  end
end
