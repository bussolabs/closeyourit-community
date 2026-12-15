require "rails_helper"

RSpec.describe Assistant::ReapExternalProposalsJob do
  it "recovers at sixty seconds, broadcasts and never sends another external call" do
    freeze_time
    account = create(:account)
    organization = create(:organization)
    puck = Coworkers::Puck.create!(account: account, organization: organization, name: "App", instructions: "Help")
    run = puck.runs.create!(kind: "chat", input: "Go")
    proposal = run.action_proposals.create!(account: account, organization: organization, kind: :external_tool, status: :running,
                                            payload: { "tool" => "write" }, execution_started_at: Time.current, execution_token: SecureRandom.uuid)
    expect_any_instance_of(Coworkers::Run).to receive(:publish).once
    expect(Coworkers::Mcp).not_to receive(:call_tool)
    travel 59.seconds do
      described_class.perform_now
      expect(proposal.reload).to be_status_running
    end
    travel 60.seconds do
      described_class.perform_now
      expect(proposal.reload).to be_status_uncertain
      expect(proposal).not_to be_confirmable
    end
  end

  it "ignores internal and completed actions" do
    internal = create(:assistant_proposal, status: :running, execution_started_at: 2.minutes.ago)
    done = create(:assistant_proposal, kind: :external_tool, status: :confirmed, execution_started_at: 2.minutes.ago)
    described_class.perform_now
    expect(internal.reload).to be_status_running
    expect(done.reload).to be_status_confirmed
  end
end
