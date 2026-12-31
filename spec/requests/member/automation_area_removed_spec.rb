# frozen_string_literal: true

require "rails_helper"

# CYRA-1512 — the Automation area is gone; bookmarks and published changelog entries still point there.
RSpec.describe "Removed Automation area", type: :request do
  %w[
    /member/automation /member/automation/numbers /member/automation/summaries /member/automation/conversations
    /member/agents /member/agents/live /member/agents/00000000-0000-0000-0000-000000000000
    /member/datasets /member/datasets/new /member/skills
  ].each do |path|
    it "sends #{path} to Coworkers" do
      get path
      expect(response).to redirect_to("/member/coworkers")
    end
  end

  %w[agents datasets skill-bundles].each do |guide|
    it "sends the #{guide} guide to the guides index" do
      get "/member/guides/#{guide}"
      expect(response).to redirect_to("/member/guides")
    end
  end

  it "leaves no Automation node in the menu" do
    expect(Navigation::Group::REGISTRY).not_to have_key("automation")
  end
end
