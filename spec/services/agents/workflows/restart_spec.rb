# frozen_string_literal: true

require "rails_helper"

# CYRA-1070 — a cancelled run never came back: the workflow is born with the ticket and nothing made a
# second one, so the ticket stayed out of the automation for good.
RSpec.describe Agents::Workflows::Restart do
  let(:organization) { create(:organization) }
  let(:project) { create(:project, organization:) }
  let(:ticket) { create(:ticket, organization:, project:, with_agent_workflow: true) }
  let(:workflow) { ticket.agent_workflow }
  let(:owner) { create(:account) }

  before do
    create(:membership, :owner, organization:, account: owner)
    workflow.update!(triage_started_at: 2.hours.ago, triaged_at: 2.hours.ago, planned_at: 1.hour.ago,
                     cancelled_at: 10.minutes.ago, cancelled_by: owner, cancellation_reason: "Start over")
  end

  it "replaces the cancelled run with a new one that starts from triage" do
    result = described_class.call(workflow:, actor: owner)

    expect(result).to be_ok
    fresh = ticket.reload.agent_workflow
    expect(fresh.id).not_to eq(workflow.id)
    expect(fresh).to have_attributes(cancelled_at: nil, planned_at: nil, triage_requested_at: be_present)
    expect(fresh.ready_execution_phase).to eq("triage")
  end

  # CYRA-1331 — AC-1: a run cancelled after its staging release holds a release number, whose foreign key
  # refused the destroy (500). The number stays, kept by the ticket; the new run gets a new one at release.
  it "restarts a run that already holds a release number, keeping the number on the ticket" do
    create(:github_repository, project:)
    numero = assigned_version(workflow, "closer_staging", version: "v1.4.3-beta.1")
    workflow.update_columns(closer_staging_completed_at: 1.hour.ago, closer_staging_verified_at: 50.minutes.ago)

    result = described_class.call(workflow:, actor: owner)

    expect(result).to be_ok
    expect(numero.reload).to have_attributes(workflow_id: nil, ticket_id: ticket.id, version: "v1.4.3-beta.1")
    expect(Agents::ReleaseAssignment.where(workflow: ticket.reload.agent_workflow)).to be_empty
  end

  it "refuses a run that is not cancelled" do
    workflow.update!(cancelled_at: nil)

    expect(described_class.call(workflow:, actor: owner)).to be_err
    expect(ticket.reload.agent_workflow.id).to eq(workflow.id)
  end

  it "refuses a member without the admin or owner role" do
    member = create(:membership, organization:, role: :member).account

    expect(described_class.call(workflow:, actor: member)).to be_err
    expect(ticket.reload.agent_workflow.id).to eq(workflow.id)
  end

  it "refuses a concluded ticket" do
    ticket.update_columns(status_id: create(:ticket_status, :done, organization:).id)

    expect(described_class.call(workflow:, actor: owner)).to be_err
    expect(ticket.reload.agent_workflow.id).to eq(workflow.id)
  end

  it "does not replace the new workflow when a second restart holds a stale instance" do
    stale = Agents::Workflow.find(workflow.id)
    expect(described_class.call(workflow:, actor: owner)).to be_ok
    new_id = ticket.reload.agent_workflow.id
    expect(described_class.call(workflow: stale, actor: owner)).to be_err
    expect(ticket.reload.agent_workflow.id).to eq(new_id)
  end
end
