# frozen_string_literal: true

require "rails_helper"

# CYRA-1422 — one rule for «a person already rejected this delivery», read one workflow at a time, in bulk
# and in SQL: the three readings must agree.
RSpec.describe Agents::Workflows::RejectedDelivery do
  let(:organization) { create(:organization) }
  let(:project) { create(:project, organization:) }

  def delivered(verified_at: 1.hour.ago, **attributes)
    ticket = create(:ticket, organization:, project:)
    create(:agent_workflow, ticket:, planned_at: verified_at - 3.minutes, approved_at: verified_at - 2.minutes,
                            autopilot_completed_at: verified_at - 1.minute, candidate_verified_at: verified_at,
                            **attributes)
  end

  def reject!(workflow, at:)
    Ticketing::Event.create!(organization:, ticket: workflow.ticket, action: described_class::ACTION,
                             created_at: at, data: { "reason" => "No" })
  end

  def readings(workflow)
    [ described_class.rejected?(workflow),
      described_class.rejected_ids([ workflow ]).include?(workflow.id),
      described_class.awaiting_ticket_ids.pluck(:ticket_id).include?(workflow.ticket_id) ]
  end

  it "is false on a delivery nobody rejected" do
    expect(readings(delivered)).to eq([ false, false, false ])
  end

  it "is true on a rejection written after the check of the delivery" do
    workflow = delivered
    reject!(workflow, at: 10.minutes.ago)

    expect(readings(workflow)).to eq([ true, true, true ])
  end

  it "counts a rejection written at the same instant as the check" do
    workflow = delivered
    reject!(workflow, at: workflow.candidate_verified_at)

    expect(readings(workflow)).to eq([ true, true, true ])
  end

  it "forgets the rejection once a newer delivery is checked after it" do
    workflow = delivered(verified_at: 2.hours.ago)
    reject!(workflow, at: 90.minutes.ago)
    workflow.update!(candidate_verified_at: 1.hour.ago)

    expect(readings(workflow)).to eq([ false, false, false ])
  end

  it "says nothing about a workflow whose delivery is not checked" do
    workflow = delivered
    reject!(workflow, at: 10.minutes.ago)
    workflow.update!(candidate_verified_at: nil)

    expect(readings(workflow)).to eq([ false, false, false ])
  end

  it "does not attach a legacy rejection to a candidate verified later than the workflow timestamp" do
    workflow = delivered
    reject!(workflow, at: 10.minutes.ago)
    candidate = create(:agent_delivery_candidate, :verified_passing, workflow:, organization:)
    workflow.update!(review_candidate: candidate)

    expect(readings(workflow)).to eq([ false, false, false ])
  end

  it "leaves out of the SQL reading the workflows that no longer wait for a person" do
    approved = delivered(autopilot_approved_at: 30.minutes.ago)
    blocked = delivered(blocked_at: 30.minutes.ago, blocked_phase: "autopilot", blocked_kind: "held_by_person",
                        blocked_reason: "held_by_person: CTO")
    [ approved, blocked ].each { |workflow| reject!(workflow, at: 40.minutes.ago) }

    expect(described_class.awaiting_ticket_ids.pluck(:ticket_id)).to be_empty
  end

  it "reads many workflows with one query" do
    workflows = Array.new(3) { delivered }
    reject!(workflows.first, at: 10.minutes.ago)
    queries = []
    callback = ->(*, payload) { queries << payload[:sql] if payload[:sql].include?("ticketing_events") }

    ids = ActiveSupport::Notifications.subscribed(callback, "sql.active_record") do
      described_class.rejected_ids(workflows)
    end

    expect(ids).to eq(Set[workflows.first.id])
    expect(queries.size).to eq(1)
  end
end
