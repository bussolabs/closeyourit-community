require "rails_helper"

RSpec.describe Assistant::Proposals::ExternalConfirmation do
  let(:organization) { create(:organization) }
  let(:account) { create(:account).tap { |a| create(:membership, account: a, organization: organization, role: :owner) } }
  let(:puck) { Coworkers::Puck.create!(account: account, organization: organization, name: "App", instructions: "Help") }
  let(:run) { puck.runs.create!(kind: "chat", input: "Go", account: account) }
  let(:connection) { puck.connections.create!(provider: "mcp", name: "App", url: "https://example.com/mcp", access: "write") }
  let(:proposal) do
    run.action_proposals.create!(organization: organization, account: account, kind: :external_tool,
                                payload: { "connection_id" => connection.id, "tool" => "write" })
  end

  before do
    allow(NetworkGuard).to receive_messages(safe_url?: true, private_target?: false)
    allow_any_instance_of(Coworkers::Run).to receive(:publish)
  end

  def confirm
    Assistant::Proposals::Confirm.call(proposal: proposal, account: account, organization: organization)
  end

  it "refuses an external call before an enclosing transaction commits" do
    expect(Coworkers::Mcp).not_to receive(:call_tool)
    Assistant::Proposal.transaction do
      expect(confirm.error.code).to eq("R409-PROPOSAL-001")
      expect(proposal.reload).to be_status_pending
    end
  end

  it "keeps an interrupted call uncertain and refuses a repeat" do
    allow(Coworkers::Mcp).to receive(:call_tool).and_raise(Coworkers::Mcp::Error, "timeout")
    expect(confirm).to be_err
    expect(proposal.reload).to be_status_uncertain
    expect(confirm.error.code).to eq("R409-PROPOSAL-001")
    expect(Coworkers::Mcp).to have_received(:call_tool).once
  end

  it "fences a late response after recovery, verification and a newer reservation" do
    old_attempt = described_class.new(proposal)
    proposal.with_lock { expect(old_attempt.reserve).to be_ok }
    old_token = proposal.execution_token
    proposal.update!(execution_started_at: 61.seconds.ago)
    Assistant::ReapExternalProposalsJob.perform_now
    expect(proposal.reload.verify_external_absence!(account: account, token: old_token, acknowledged: "1", evidence: "Operator confirmed termination without effects")).to be(true)
    new_attempt = described_class.new(proposal)
    proposal.with_lock { expect(new_attempt.reserve).to be_ok }
    new_token = proposal.execution_token
    allow(Coworkers::Mcp).to receive(:call_tool).and_return(error: false, text: "Late result")

    expect(old_attempt.execute).to be_err
    expect(proposal.reload).to have_attributes(status: "running", execution_token: new_token)
    expect(new_token).not_to eq(old_token)
    expect(new_attempt.execute).to be_ok
  end

  it "refuses stale, missing and unauthorized verification and discard while running" do
    attempt = described_class.new(proposal)
    proposal.with_lock { attempt.reserve }
    expect(proposal.discard_safely!).to be(false)
    token = proposal.execution_token
    expect(proposal.verify_external_absence!(account: account, token: token, acknowledged: "1", evidence: "Checked")).to be(false)
    proposal.update!(status: :uncertain)
    expect(proposal.verify_external_absence!(account: create(:account), token: token, acknowledged: "1", evidence: "Checked")).to be(false)
    expect(proposal.verify_external_absence!(account: account, token: SecureRandom.uuid, acknowledged: "1", evidence: "Checked")).to be(false)
    expect(proposal.verify_external_absence!(account: account, token: token, acknowledged: "0", evidence: "Checked")).to be(false)
    expect(proposal.verify_external_absence!(account: account, token: token, acknowledged: "1", evidence: " ")).to be(false)
    expect(proposal.discard_safely!).to be(false)
  end

  it "refuses revoked access before calling the external app" do
    allow(Coworkers::Apps).to receive(:reachable?).and_return(false)
    expect(Coworkers::Mcp).not_to receive(:call_tool)
    expect(confirm.error.code).to eq("R404-PROPOSAL-001")
    expect(proposal.reload).to be_status_failed
    expect(proposal.execution_started_at).to be_nil
  end
end
