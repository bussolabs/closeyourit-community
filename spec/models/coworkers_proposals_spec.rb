require "rails_helper"

RSpec.describe "Coworkers saved proposals" do
  let(:puck) { Coworkers::Puck.create!(account: create(:account), organization: create(:organization), name: "Researcher", instructions: "Cite sources") }
  let(:proposal) { { "objective" => "Research Cattolica", "activities" => "Read public sources", "limits" => "No writes" } }
  let(:chat) { puck.runs.create!(kind: "chat", input: "Research", status: "completed", proposed_task: proposal) }

  before { allow(Coworkers).to receive(:enabled?).and_return(true) }

  it "rejects malformed proposal fields" do
    [ nil, [], { "objective" => "Only one field" }, proposal.merge("limits" => "x" * 2001) ].each do |value|
      chat.proposed_task = value
      expect(chat).not_to be_valid
      expect(chat.errors[:proposed_task]).to be_present
    end
  end

  it "supersedes the older proposals as soon as discussion resumes, so the Mac cannot take them" do
    chat
    Coworkers::Start.call(puck:, kind: "chat", input: "Change the plan")
    expect(chat.reload.proposal_superseded).to be(true)
  end
end
