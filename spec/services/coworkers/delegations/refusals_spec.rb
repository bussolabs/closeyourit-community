# frozen_string_literal: true

require "rails_helper"
require_relative "examples"

RSpec.describe "Refused team handoffs" do
  include_context "approved team handoff"

  def mandate(event_id = handoff_event.id)
    Coworkers::Delegations::Mandate.new(account:, organization:, device_id: device.id, event_id:)
  end

  def access(id, person: account)
    Coworkers::Delegations::Access.call(account: person, organization:, delegation_id: id)
  end

  it "accepts only an existing request that is still about its ticket and team" do
    [ nil, "x", SecureRandom.uuid ].each { |id| expect { mandate(id) }.to raise_error(ActiveRecord::RecordNotFound) }
    expect(mandate.choices.map(&:specialist_id)).to eq([ specialist.id ])
    handoff_event.message.update_columns(coworker_ticket_id: nil, coworker_project_id: nil, coworker_link_id: nil)
    expect { mandate }.to raise_error(ActiveRecord::RecordNotFound)
  end

  it "offers no path through a role with a misleading or missing name" do
    specialist.update_columns(name: "Do\u202Enot")
    expect(mandate.choices).to be_empty
    specialist.update_columns(name: "")
    expect(mandate.choices).to be_empty
    specialist.update_columns(name: "x" * 2000)
    expect(mandate.choices).to be_empty
  end

  it "recognizes the saved path only for the same ticket and an unchanged identity" do
    proposal = Assistant::Proposal.find(Coworkers::PlanBranch.find(handoff_plan["id"]).proposal_id)
    identity = branch.terms.fetch("mandate")
    fields = ->(item, value) { Coworkers::Delegations::Mandate.fields_for(proposal.reload, item, value) }
    expect(fields.call(ticket, identity)).to be_present
    expect(fields.call(work, identity)).to be_nil
    expect(fields.call(ticket, "text")).to be_nil
    expect(fields.call(ticket, [ SecureRandom.uuid, *identity.drop(1) ])).to be_nil
    expect(fields.call(ticket, [ *identity[0..3], SecureRandom.uuid, identity.last ])).to be_nil
    run.update!(context: { "thread" => { "untrusted" => true } })
    expect(fields.call(ticket, identity)).to be_nil
  end

  it "refuses a specialist outside the request and a second plan for the same request" do
    expect(prepare(event_id: handoff_event.id, specialist_id: SecureRandom.uuid)).to be_err
    expect(prepare(work, **handoff_options)).to be_err
    approve_handoff
    expect(prepare(work, **handoff_options)).to be_err
  end

  it "opens a delegation only while it is running and only for its operator" do
    [ nil, "x", SecureRandom.uuid ].each { |id| expect(access(id)).to be_err }
    approve_handoff
    expect(offers.size).to eq(1)
    expect(dispatch(:claim)).to be_ok
    expect(access(delegation.id)).to be_ok
    expect(access(delegation.id, person: nil)).to be_err
    expect(access(delegation.id, person: create(:membership, organization:).account)).to be_err
    allow(Agents::Leases::Clock).to receive(:current).and_return(1.day.from_now)
    expect(access(delegation.id)).to be_err
  end

  it "shows the current state of each request and nothing without requests" do
    states = -> { Coworkers::Delegations::Visibility.responses([ handoff_event ])[handoff_event.id]&.status }
    expect(Coworkers::Delegations::Visibility.responses([])).to eq({})
    expect(states.call).to be_nil
    approve_handoff
    expect(states.call).to eq("waiting")
    expect(offers.size).to eq(1)
    expect(states.call).to eq("coordinating")
    expect(dispatch(:claim)).to be_ok
    assignment.update!(stop_requested_at: Time.current)
    expect(states.call).to eq("stopping")
  end
end
