# frozen_string_literal: true

require "rails_helper"
require_relative "examples"

RSpec.describe "Authorized Mac delegation" do
  include_context "approved team handoff"

  it "exposes a scoped view only to the operator of a currently reserved delegation" do
    work = approve_handoff
    args = { account:, organization:, delegation_id: delegation.id }
    expect(Coworkers::Delegations::Access.call(**args)).to be_err
    expect(offers.size).to eq(1)
    expect(dispatch(:claim)).to be_ok
    access = Coworkers::Delegations::Access.call(**args)
    expect(access.value).to have_attributes(team_id: team.id, project_id: project.id, puck_id: specialist.id,
                                            parent_puck_id: leader.id, assignment_id: work.id)
    expect(Coworkers::Delegations::Access.call(**args, account: create(:membership, organization:).account)).to be_err
    expect(decide(handoff_plan, decision: "revoke")).to be_ok
    expect(Coworkers::Delegations::Access.call(**args)).to be_err
  end

  it "occupies one real slot, transfers it, restores the lead once and keeps the original response" do
    record = approve_handoff
    expect(dispatch(:claim)).to be_err
    expect(Coworkers::Limits.reservations(organization)).to eq(0)
    expect(offers.sole).to eq(assignment_id: record.id, version: record.version)
    until_time = delegation.offered_until
    expect(offers.sole[:assignment_id]).to eq(record.id)
    expect(delegation.offered_until).to eq(until_time)
    expect(Coworkers::Limits.reservations(organization)).to eq(1)
    expect(Coworkers::Limits.available?(organization, "task")).to be(false)
    expect(ticket.reload.execution_claim_id).to be_nil
    expect(dispatch(:claim)).to be_ok
    expect(delegation.attempt_id).to eq(attempt)
    expect(Coworkers::Limits.reservations(organization)).to eq(1)
    expect(dispatch(:recover, phase: "before_effect").value[:status]).to eq("resume")
    assignment.events.where(kind: "reserved").update_all(created_at: Agents::Leases::Clock.current - 16.seconds)
    expect(dispatch(:renew)).to be_ok
    proof = dispatch(:deliver, outcome: "passed").value
    expect(proof).to include(assignment_id: record.id, attempt_id: attempt)
    expect(Coworkers::Limits.reservations(organization)).to eq(0)
    answer = delegation
    expect(answer.proof).to eq(proof.as_json)
    expect(answer.resumed_at).to be_present
    expect(dispatch(:deliver, outcome: "passed").value).to eq(proof)
    expect(dispatch(:recover, phase: "after_effect").value[:proof]).to eq(proof)
    expect(delegation.resumed_at).to eq(answer.resumed_at)
    expect(delegation.room_event_id).to eq(handoff_event.id)
    expect(offers).to be_empty
  end

  it "refuses plain instructions, a cycle, a changed ticket and file operations" do
    expect(prepare(event_id: handoff_event.id)).to be_err
    expect(prepare(specialist_id: specialist.id)).to be_err
    expect(prepare(**handoff_options.merge(specialist_id: leader.id))).to be_err
    expect(prepare(**handoff_options, **documents)).to be_err
    expect(prepare(work, **handoff_options)).to be_err
    run.update!(context: { "thread" => { "untrusted" => true } })
    expect(prepare(**handoff_options)).to be_err
    expect(Coworkers::PlanBranch.where(account_id: account.id)).to be_empty
  end

  it "caps a path at two authorized delegations" do
    child = report_to(specialist, "Editor")
    another = report_to(child, "Writer")
    expect(prepare(**handoff_options.merge(specialist_id: another.id))).to be_err
    plan = prepare(**handoff_options.merge(specialist_id: child.id)).value
    expect(plan["delegation"].length).to eq(4)
    expect(decide(plan)).to be_ok
    expect(offers.size).to eq(1)
    expect(dispatch(:claim)).to be_ok
    expect(delegation.puck_id).to eq(child.id)
  end

  it "never resumes after removal and regrant or a late report" do
    approve_handoff
    expect(offers.size).to eq(1)
    expect(dispatch(:claim)).to be_ok
    command(:revoke, puck_id: specialist.id, project_id: project.id)
    command(:grant, puck_id: specialist.id, project_id: project.id)
    assignment.events.where(kind: "reserved").update_all(created_at: Agents::Leases::Clock.current - 16.seconds)
    expect(dispatch(:renew)).to be_err
    expect(dispatch(:deliver, outcome: "passed")).to be_err
    expect(dispatch(:recover, phase: "before_effect").value[:status]).to eq("review")
    expect(ticket.reload.execution_claim_id).to eq(attempt)
    expect(dispatch(:stop, phase: "before_effect")).to be_ok
    expect(delegation.resumed_at).to be_nil
  end

  it "closes an offer without granting a stale claim after revocation" do
    approve_handoff
    expect(offers.size).to eq(1)
    expect(decide(handoff_plan, decision: "revoke")).to be_ok
    expect(Coworkers::Limits.reservations(organization)).to eq(0)
    expect(dispatch(:claim)).to be_err
    expect(delegation.delegated_at).to be_nil
  end

  it "releases the slot at the deadline and gives ordinary work a turn" do
    delegated = approve_handoff
    other = work
    expect(decide(prepare(other).value)).to be_ok
    expect(offers.sole[:assignment_id]).to eq(delegated.id)
    now = Agents::Leases::Clock.current
    delegation.update!(started_at: now - 46.seconds, offered_at: now - 46.seconds, offered_until: now - 1.second)
    expect(Coworkers::Limits.reservations(organization)).to eq(0)
    expect(dispatch(:claim)).to be_err
    expect(offers.sole[:assignment_id]).to eq(assignment(other).id)
    expect(delegation.offers).to eq(1)
    expect(dispatch(:claim, other)).to be_ok
    expect(offers).to be_empty
  end

  it "never treats an incomplete handoff as an unrestricted manifest check" do
    approve_handoff
    delegation.destroy!
    expect(offers).to be_empty
    expect(dispatch(:claim)).to be_err
    expect(ticket.reload.execution_claim_id).to be_nil
  end

  it "counts a single budget and rolls back a failed transfer without losing the lead" do
    approve_handoff
    cap = Coworkers::Limits.tokens("task")
    budget = Coworkers::Budget.create!(organization:, monthly_token_cap: cap - 1)
    expect(offers).to be_empty
    budget.update!(monthly_token_cap: cap)
    expect(offers.size).to eq(1)
    expect(Coworkers::Budget.used_this_month(organization)).to eq(cap)
    budget.update!(monthly_token_cap: cap - 1)
    expect(dispatch(:claim)).to be_err
    expect(delegation.delegated_at).to be_nil
    expect(Coworkers::Limits.reservations(organization)).to eq(1)
    budget.update!(monthly_token_cap: cap)
    expect(dispatch(:claim)).to be_ok
    expect(Coworkers::Budget.used_this_month(organization)).to eq(cap)
  end

  it "fences expired replies and returns failures as failures" do
    approve_handoff
    expect(offers.size).to eq(1)
    expect(dispatch(:claim)).to be_ok
    assignment.events.where(kind: "reserved").update_all(created_at: Agents::Leases::Clock.current - 16.seconds)
    expect(dispatch(:renew)).to be_ok
    expect(dispatch(:deliver, outcome: "failed")).to be_ok
    expect(delegation.proof.fetch("outcome")).to eq("failed")
    expect(dispatch(:deliver, outcome: "passed")).to be_err
    expect(dispatch(:deliver, outcome: "failed", attempt_id: SecureRandom.uuid)).to be_err
    delegation.destroy!
    expect(dispatch(:deliver, outcome: "failed")).to be_err
    expect(dispatch(:recover, phase: "after_effect")).to be_err
  end

  it "rejects a late delivery without returning a successful answer" do
    approve_handoff
    expect(offers.size).to eq(1)
    expect(dispatch(:claim)).to be_ok
    ticket.reload.update!(execution_claim_until: 1.second.ago)
    expect(dispatch(:deliver, outcome: "passed")).to be_err
    expect(delegation.resumed_at).to be_nil
    expect(Coworkers::Limits.reservations(organization)).to eq(1)
  end
end
