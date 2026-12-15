require "rails_helper"

RSpec.describe "External proposal verification", type: :request do
  let(:organization) { create(:organization) }
  let(:account) { create(:account) }
  let(:puck) { Coworkers::Puck.create!(account: account, organization: organization, name: "App", instructions: "Help") }
  let(:run) { puck.runs.create!(kind: "chat", input: "Go", status: "completed") }
  let!(:proposal) do
    run.action_proposals.create!(organization: organization, account: account, kind: :external_tool, status: :uncertain,
                                execution_token: SecureRandom.uuid, payload: { "tool" => "write" })
  end

  before do
    create(:membership, account: account, organization: organization, role: :owner)
    allow(Coworkers).to receive(:enabled?).and_return(true)
    post login_path, params: { email: account.email, password: "Secret123!" }
  end

  it "shows a verification form instead of a retry and requires a declaration" do
    get member_coworker_path(puck)
    expect(response.body).to include('data-test="coworkers-action-verify"')
    expect(response.body).not_to include('data-test="coworkers-action-confirm"')
    post verify_member_coworker_proposal_path(puck, proposal), params: { execution_token: proposal.execution_token, evidence: "No record" }
    expect(proposal.reload).to be_status_uncertain
    expect(flash[:alert]).to be_present
  end

  it "records owner evidence and enables a separate confirmation without sending anything" do
    expect(Coworkers::Mcp).not_to receive(:call_tool)
    post verify_member_coworker_proposal_path(puck, proposal), params: {
      execution_token: proposal.execution_token, acknowledged: "1", evidence: "Provider confirmed operation ended without effects"
    }
    expect(response).to have_http_status(:see_other)
    expect(proposal.reload).to be_confirmable
    expect(proposal.payload.dig("external_verification", "account_id")).to eq(account.id)
  end

  it "refuses verification of another owner's proposal" do
    proposal.update!(account: create(:account))
    post verify_member_coworker_proposal_path(puck, proposal), params: { execution_token: proposal.execution_token, acknowledged: "1", evidence: "Checked" }
    expect(response).to have_http_status(:not_found)
    expect(proposal.reload).to be_status_uncertain
  end
end
