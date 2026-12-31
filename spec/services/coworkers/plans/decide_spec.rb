# frozen_string_literal: true

require "rails_helper"
require_relative "examples"

RSpec.describe "Local plan decisions" do
  include_context "local plan operator"

  it "keeps the selected paths out of diagnostic SQL logs" do
    path = "docs/#{SecureRandom.hex(16)}.md"
    stream = StringIO.new
    observer = ActiveSupport::Logger.new(stream)
    Rails.logger.broadcast_to(observer)
    begin
      expect(prepare(**documents.merge(writes: [ path ]))).to be_ok
      expect(stream.string.include?(path)).to be(false)
    ensure
      Rails.logger.stop_broadcasting_to(observer)
    end
  end

  it "keeps local mandates out of legacy decisions without hiding ordinary proposals" do
    plan = prepare.value
    legacy = run.action_proposals.create!(organization:, account:, kind: :create_todo, payload: { "plan_id" => plan["id"], "title" => "Manual" })
    expect(branch.proposal.discard_safely!).to be(false)
    entries = CoworkerRunSerializer.new(run.reload).serializable_hash.as_json.fetch("proposals")
    expect(entries.pluck("id")).to eq([ legacy.id ])
    expect(legacy.discard_safely!).to be(true)
    expect(decide(plan)).to be_ok
  end

  it "permits at most twenty explicitly selected branches and paginates without duplicates" do
    plans = Array.new(21) { prepare(work).value }
    first = Coworkers::Plans::List.call(**operator, page: 1).value
    second = Coworkers::Plans::List.call(**operator, page: 2).value
    expect(first[:more]).to be(true)
    expect(second[:more]).to be(false)
    expect(first[:plans].size).to eq(20)
    expect(first[:plans] + second[:plans]).to match_array(plans)
    expect(decide(*plans)).to be_err
    expect(decide(*first[:plans])).to be_ok
    expect(Coworkers::Assignment.where(account_id: account.id).count).to eq(20)
  end

  it "requires a separate decision and one receipt per ticket" do
    plan = prepare.value
    expect(plan).to include("role" => puck.name, "group_id" => run.id, "version" => 1, "objective" => ticket.title,
                            "check" => "bundle_v1", "operations" => [ "read" ], "writes" => [], "status" => "pending")
    expect(prepare.value).to eq(plan)
    proposal = branch.proposal
    expect(Coworkers::Assignments::Approve.call(account:, organization:, receipt: Coworkers::Assignments::Preview.receipt(proposal))).to be_err
    expect(Assistant::Proposals::Confirm.call(account:, organization:, proposal:)).to be_err
    expect(Coworkers::Assignment.where(ticket_id: ticket.id)).to be_empty
    expect(decide(plan)).to be_ok
    expect(decide(plan, source: "mac").error.code).to eq("R409-COWORKERS-031")
    expect(branch.decision_source).to eq("web")
    expect(assignment.events.pluck(:kind)).to eq([ "approved" ])
    expect(ticket.reload.execution_destination).to eq("puckies")
    expect(ticket.execution_version).to eq(1)
    expect(dispatch(:claim)).to be_ok
  end

  it "invalidates one branch only and cannot commit half a multi-ticket decision" do
    first = prepare.value
    second = prepare(work).value
    replacement = prepare(ticket, **documents).value
    expect(replacement.fetch("changes")).to include("writes", "folders", "check")
    expect(replacement.fetch("version")).to eq(2)
    expect(decide(second, first).error.code).to eq("R409-COWORKERS-032")
    expect(Coworkers::Assignment.where(account_id: account.id)).to be_empty
    expect(decide(second, replacement, source: "mac")).to be_ok
    expect(Coworkers::Assignment.where(account_id: account.id).size).to eq(2)
    expect(branch.decision_source).to eq("mac")
    expect(assignment.status).to eq("waiting")
    expect(Coworkers::Assignments::Presentation.new.summary(assignment).fetch(:reason)).to eq("waiting_for_dispatch")
    checks = Coworkers::Assignments::MacControls.call(account:, organization:).value.rows
    expect(checks.map(&:id)).to include(assignment.id)
    expect(ticket.reload.execution_claim_id).to be_nil
    events = Coworkers::Assignments::Dispatch.call(device:, operation: :events, input: {}).value.fetch(:events)
    expect(events.size).to eq(1)
    expect(events.first[:assignment_id]).not_to eq(assignment.id)
    expect(decide(replacement, decision: "revoke")).to be_ok
    expect(assignment.status).to eq("cancelled")
  end

  it "does not grant authority over an implicit, ambiguous or escaping path" do
    [ "../a", "docs/../a", "docs/a?", "docs/*", "Docs/guide.md", "docs/.git/a", "docs/a\\b",
      "docs/%2e", "/docs/x", "docs//x", "docs/a.", "docs/a\n", "docs/b c", "docs/a/.", "docs/é" ].each do |bad|
      expect(prepare(**documents.merge(writes: [ bad ]))).to be_err
    end
    expect(prepare(**documents.merge(writes: []))).to be_err
    expect(prepare(**documents.merge(writes: %w[docs/a docs/A]))).to be_err
    expect(prepare(**documents.merge(writes: %w[docs/a docs/a/b]))).to be_err
    expect(prepare(writes: [ "Contents/file" ])).to be_err
    expect(prepare(check: "publish")).to be_err
    expect(run.action_proposals).to be_empty
  end

  it "requires exact membership, device, contents, policy and current run scope" do
    plan = prepare.value
    expect(decide(plan, device_id: SecureRandom.uuid)).to be_err
    expect(decide(plan, account: create(:membership, organization:).account)).to be_err
    expect(decide(plan, plan)).to be_err
    expect(decide(plan.merge("digest" => "0" * 64))).to be_err
    expect(decide(plan.merge("version" => "1"))).to be_err
    ticket.update!(description: "Changed after review")
    expect(decide(plan).error.code).to eq("R409-COWORKERS-032")
    changed = prepare.value
    expect(changed["changes"]).to include("content_version")
    rule = puck.rules.create!(action: "start_agent_work", decision: "deny")
    expect(decide(changed)).to be_err
    rule.destroy!
    run.update!(stop_requested: true)
    expect(decide(changed)).to be_err
    expect(ticket.reload.execution_version).to eq(0)
  end

  it "does not grant a newly edited ticket an earlier mandate" do
    plan = prepare.value
    expect(decide(plan)).to be_ok
    ticket.update!(description: "Another objective")
    expect(dispatch(:claim)).to be_err
    expect(decide(plan, decision: "revoke")).to be_ok
    expect(assignment.status).to eq("cancelled")
    expect(prepare.value.fetch("version")).to eq(2)
  end

  it "revokes a running mandate and waits for a verified Mac stop" do
    plan = prepare.value
    expect(decide(plan)).to be_ok
    expect(dispatch(:claim)).to be_ok
    expect(decide(plan, decision: "revoke", source: "mac")).to be_ok
    expect(branch.status).to eq("revoked")
    expect(branch.revocation_source).to eq("mac")
    expect(ticket.reload.execution_claim_id).to eq(attempt)
    expect(dispatch(:renew)).to be_err
    expect(dispatch(:deliver, outcome: "passed")).to be_err
    expect(dispatch(:recover, phase: "before_effect").value[:status]).to eq("stop_requested")
    expect(dispatch(:stop, phase: "before_effect").value[:status]).to eq("stopped")
    expect(ticket.reload.execution_claim_id).to be_nil
    expect(dispatch(:claim)).to be_err
  end

  %w[reject revise].each do |decision|
    it "keeps #{decision} distinct from authorization" do
      plan = prepare.value
      expect(decide(plan, decision:)).to be_ok
      expect(branch.status).to eq(decision == "reject" ? "rejected" : "revision_requested")
      expect(decide(plan)).to be_err
      expect(ticket.reload.execution_version).to eq(0)
    end
  end

  %w[expired revoked removed].each do |reason|
    it "does not let a #{reason} pending plan block an independent manual decision forever" do
      receipt = Coworkers::Assignments::Prepare.call(organization:, account:, run_id: run.id, ticket_id: ticket.id).value
      prepare
      expect(Coworkers::Assignments::Approve.call(account:, organization:, receipt:)).to be_err
      case reason
      when "expired" then Coworkers::PlanBranch.where(ticket_id: ticket.id).update_all(expires_at: 1.minute.ago)
      when "revoked" then device.update!(revoked_at: Time.current)
      when "removed" then branch.proposal.destroy!
      end
      expect(Coworkers::Assignments::Approve.call(account:, organization:, receipt:)).to be_ok
      expect(ticket.reload.execution_destination).to eq("puckies")
    end
  end

  it "refuses inconsistent file constraints even with an otherwise matching fingerprint" do
    plan = prepare(**documents).value
    original = branch
    proposal = original.proposal
    base = proposal.payload.except("plan_id", "plan_digest").merge("check" => "bundle_v1")
    digest = Coworkers::Plans::Terms.fingerprint(original, base)
    Coworkers::PlanBranch.where(id: original.id).update_all(fingerprint: digest)
    proposal.update!(payload: base.merge("plan_id" => original.id, "plan_digest" => digest))
    expect(decide(plan.merge("digest" => digest))).to be_err
    expect(ticket.reload.execution_version).to eq(0)
  end
end
