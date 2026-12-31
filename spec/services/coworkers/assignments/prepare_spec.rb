# frozen_string_literal: true

require "rails_helper"

RSpec.describe "Local Mac approval" do
  let(:organization) { create(:organization) }
  let(:account) { create(:membership, organization:, role: :owner).account }
  let(:project) { create(:project, organization:) }
  let!(:ticket) { create(:ticket, :agent_workable, organization:, project:, with_agent_workflow: true) }
  let(:puck) { Coworkers::Puck.create!(organization:, account:, name: "Reader", instructions: "Review") }
  let!(:run) do
    puck.runs.create!(kind: "chat", status: "completed", input: "Private conversation", account:,
                      scope: Coworkers::Scope.capture(account:, organization:, puck:))
  end

  def prepare(**options)
    Coworkers::Assignments::Prepare.call(organization:, account:, run_id: run.id, ticket_id: ticket.id, **options)
  end

  def approve(receipt, **options)
    Coworkers::Assignments::Approve.call(organization:, account:, receipt:, **options)
  end

  it "prepares one explicit receipt without scheduling work, notification or ticket changes" do
    now = Agents::Leases::Clock.current
    notifications = Alerting::Notification.count
    runs = Coworkers::Run.count
    receipt = nil
    expect do
      receipt = prepare.value
      expect(prepare.value).to eq(receipt)
    end.not_to have_enqueued_job
    expect(receipt).to include("account_id" => account.id, "organization_id" => organization.id,
                               "puck_id" => puck.id, "run_id" => run.id, "ticket_id" => ticket.id,
                               "project_id" => project.id, "execution_version" => 0, "ticket_title" => ticket.title,
                               "destination" => "puckies", "device" => "local_mac", "token_limit" => 400_000,
                               "runtime_seconds" => 1800, "claim_seconds" => 45)
    expect(Time.iso8601(receipt.fetch("expires_at"))).to be_within(5.seconds).of(now + 24.hours)
    expect(receipt.to_json).not_to include(run.input)
    expect(run.action_proposals.reload.sole).to be_status_pending
    expect(ticket.reload.execution_destination).to eq("legacy")
    expect(Coworkers::Assignment.where(ticket_id: ticket.id)).to be_empty
    expect(Alerting::Notification.count).to eq(notifications)
    expect(Coworkers::Run.count).to eq(runs)
    expect(approve(receipt)).to be_ok
    expect(approve(receipt)).to be_ok
    expect(ticket.reload.execution_destination).to eq("puckies")
    expect(Coworkers::Assignment.where(ticket_id: ticket.id).sole.status).to eq("waiting")
    expect(ticket.execution_claim_id).to be_nil
  end

  it "requires the exact receipt with every field, including the proposal identity" do
    receipt = prepare.value
    proposal = Assistant::Proposal.find(receipt.fetch("proposal_id"))
    expect(Assistant::Proposals::Confirm.call(proposal:, account:, organization:)).to be_err
    expect(approve(nil)).to be_err
    expect(approve(receipt.merge("extra" => true))).to be_err
    receipt.each_key do |key|
      expect(approve(receipt.except(key))).to be_err
      expect(approve(receipt.merge(key => "changed"))).to be_err
    end
    expect(proposal.reload).to be_status_pending
    expect(ticket.reload.execution_version).to eq(0)
    expect(approve(receipt)).to be_ok
  end

  it "refuses a stale ticket or stopped run without consuming the decision" do
    receipt = prepare.value
    proposal = Assistant::Proposal.find(receipt.fetch("proposal_id"))
    ticket.update!(title: "Changed goal")
    expect(approve(receipt)).to be_err
    expect(proposal.reload).to be_status_pending
    ticket.update!(title: receipt.fetch("ticket_title"))
    run.update!(stop_requested: true)
    expect(approve(receipt)).to be_err
    expect(proposal.reload).to be_status_pending
    expect(prepare).to be_err
    expect(ticket.reload.execution_version).to eq(0)
  end

  def demote
    create(:project_membership, account:, project:)
    %w[tickets.edit tickets.assign].each do |key|
      Authorization::AccountPermission.create!(account:, organization:, permission_key: key, effect: :allow)
    end
    Connections::Membership.find_by!(organization:, account:).update!(role: :customer)
  end

  def claim(receipt)
    Coworkers::Assignments::Claim.call(organization:, account:, ticket_id: ticket.id, proposal_id: receipt.fetch("proposal_id"),
                                      version: 1, attempt_id: SecureRandom.uuid)
  end

  it "rejects a background watch even if the run has already finished" do
    run.update!(kind: "watch")
    expect(prepare).to be_err
    expect(run.action_proposals).to be_empty
  end

  it "rejects an external requester even if old project permissions remain" do
    receipt = prepare.value
    demote
    expect(prepare).to be_err
    expect(approve(receipt)).to be_err
    expect(run.action_proposals.reload.sole).to be_status_pending
  end

  it "checks the internal membership again at admission" do
    receipt = prepare.value
    expect(approve(receipt)).to be_ok
    demote
    expect(claim(receipt)).to be_err
    expect(ticket.reload.execution_claim_id).to be_nil
  end

  it "binds the content without including the description in the receipt" do
    ticket.update!(description: "Text not to repeat")
    receipt = prepare.value
    expect(receipt.to_json).not_to include(ticket.description)
    expect(receipt.fetch("content_version")).to match(/\A[0-9a-f]{64}\z/)
    ticket.update!(description: "New objective, same title")
    expect(approve(receipt)).to be_err
    expect(run.action_proposals.reload.sole).to be_status_pending
    replacement = prepare.value
    expect(replacement.fetch("content_version")).not_to eq(receipt.fetch("content_version"))
    expect(approve(replacement)).to be_ok
    expect(claim(replacement)).to be_ok
  end

  it "refuses to execute a new description under yesterday's approval" do
    receipt = prepare.value
    expect(approve(receipt)).to be_ok
    ticket.update!(description: "A substantially different goal")
    expect(claim(receipt)).to be_err
    expect(ticket.reload.execution_claim_id).to be_nil
  end

  it "detects an edited acceptance item even though the assignment version is unchanged" do
    condition = ticket.conditions.create!(text: "Verify access")
    receipt = prepare.value
    expect(approve(receipt)).to be_ok
    condition.update!(text: "A different condition")
    expect(claim(receipt)).to be_err
    expect(ticket.reload.execution_version).to eq(1)
  end

  it "records the actual wait for dispatch when the requester already has a recent Mac contact" do
    pairing = Coworkers::MacPairing.new(account:, organization:, token: SecureRandom.hex(32))
    expect(pairing.pair(confirmed: true)).to be_ok
    receipt = prepare.value
    expect(approve(receipt)).to be_ok
    record = Coworkers::Assignment.find_by!(proposal_id: receipt.fetch("proposal_id"))
    expect(record.events.sole.reason).to eq("waiting_for_dispatch")
    expect(Coworkers::Assignments::Presentation.new.summary(record).fetch("reason")).to eq(record.events.sole.reason)
    expect(ticket.reload.execution_claim_id).to be_nil
  end

  it "never routes a local preview through the lower-level route without the operator receipt" do
    receipt = prepare.value
    proposal = Assistant::Proposal.find(receipt.fetch("proposal_id"))
    route = Coworkers::Assignments::Route.new(proposal:, account:, organization:)
    expect(route.assign(ticket)).to be_err
    expect(proposal.reload).to be_status_pending
    expect(ticket.reload.execution_version).to eq(0)
  end

  it "preserves the original reason after a disconnect but shows the current wait" do
    pairing = Coworkers::MacPairing.new(account:, organization:, token: SecureRandom.hex(32))
    device = pairing.pair(confirmed: true).value.device
    receipt = prepare.value
    expect(approve(receipt)).to be_ok
    expect(pairing.disconnect(device.id)).to be_ok
    record = Coworkers::Assignment.find_by!(proposal_id: receipt.fetch("proposal_id"))
    expect(record.events.sole.reason).to eq("waiting_for_dispatch")
    expect(Coworkers::Assignments::Presentation.new.summary(record).fetch("reason")).to eq("mac_unavailable")
  end

  it "verifies organization and owner both before preparation and on approval" do
    other = create(:membership, organization:).account
    outsider = create(:organization)
    expect(prepare(account: other)).to be_err
    expect(prepare(organization: outsider)).to be_err
    expect(prepare(run_id: SecureRandom.uuid)).to be_err
    expect(prepare(ticket_id: SecureRandom.uuid)).to be_err
    receipt = prepare.value
    expect(approve(receipt, account: other)).to be_err
    expect(approve(receipt, organization: outsider)).to be_err
    expect(run.action_proposals.reload.sole).to be_status_pending
  end

  it "rejects a project outside the run ceiling and never unblocks a ticket" do
    another = create(:project, organization:)
    target = create(:ticket, :agent_workable, organization:, project: another, with_agent_workflow: true)
    expect(prepare(ticket_id: target.id)).to be_err
    ticket.update!(agent_eligibility: :blocked)
    expect(prepare).to be_err
    expect(run.action_proposals).to be_empty
  end
end
