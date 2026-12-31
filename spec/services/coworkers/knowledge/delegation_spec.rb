# frozen_string_literal: true

require "rails_helper"
require_relative "../delegations/examples"

RSpec.describe "Authorized handoff knowledge" do
  include_context "approved team handoff"

  def read(actor = account)
    Coworkers::Scope.knowledge_for_delegation(account: actor, organization:, delegation_id: delegation.id)
  end

  def publish(text, project_id: nil, **options)
    context = { account:, organization:, team_id: team.id, project_id: }
    row = Coworkers::Knowledge::Suggest.call(**context, title: text, body: text, source: "Review", **options).value
    Coworkers::Knowledge::Decide.call(**context, id: row.id, version: row.version, command: "approve", confirmed: true).value
  end

  it "returns only shared current knowledge while the delegation is live" do
    approve_handoff
    first = publish("General")
    publish("Local", project_id: project.id)
    expect(read).to be_err
    expect(offers.size).to eq(1)
    expect(dispatch(:claim)).to be_ok
    expect(read.value.entries.map(&:title)).to contain_exactly("General", "Local")
    expect(read(create(:membership, organization:).account)).to be_err
    publish("Replacement", previous_id: first.id, expected_version: 1)
    expect(read.value.entries.map(&:title)).to contain_exactly("Replacement", "Local")
    assignment.events.where(kind: "reserved").update_all(created_at: Agents::Leases::Clock.current - 16.seconds)
    expect(dispatch(:renew)).to be_ok
    expect(dispatch(:deliver, outcome: "passed")).to be_ok
    expect(read).to be_err
  end

  it "cuts off access when the operator revokes the plan" do
    approve_handoff
    expect(offers.size).to eq(1)
    expect(dispatch(:claim)).to be_ok
    expect(read).to be_ok
    expect(decide(handoff_plan, decision: "revoke")).to be_ok
    expect(read).to be_err
  end
end
