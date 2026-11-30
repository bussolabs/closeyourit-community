# frozen_string_literal: true

require "rails_helper"

# The morning summary of the day before: the facts of one calendar day in Rome, written once per organization.
RSpec.describe Agents::DailySummaries::Write do
  let(:organization) { create(:organization) }
  let(:project) { create(:project, organization:) }
  let(:person) { create(:account) }
  let(:day) { Date.new(2026, 11, 29) }
  let(:noon) { Time.zone.local(2026, 11, 29, 12) }

  around { |example| travel_to(Time.zone.local(2026, 11, 30, 7)) { example.run } }

  def workflow(project: self.project, **attributes)
    ticket = create(:ticket, organization: project.organization, project:, with_agent_workflow: true)
    ticket.agent_workflow.tap { |flow| flow.update!(created_at: noon - 3.days, **attributes) }
  end

  def released(at: noon, **attributes) = workflow(completed_at: at, **attributes)

  def event(flow, action, at: noon)
    create(:ticket_event, ticket: flow.ticket, action:, actor: nil, actor_name: "System", data: {}, created_at: at)
  end

  def write(org = organization) = described_class.call(organization: org, day:)

  def kinds(summary) = summary.lines.order(:kind).pluck(:kind)

  it "writes nothing on a day with no facts" do
    workflow(completed_at: noon - 2.days)

    expect(write).to be_nil
    expect(Agents::DailySummary.count).to eq(0)
  end

  it "writes nothing when the only thing to say is a wait" do
    workflow(triaged_at: noon - 2.days, planned_at: noon - 2.days)

    expect(write).to be_nil
  end

  it "lists the tickets that reached production, with the numbers page's rule of «without a person»" do
    3.times { released }
    released(approved_by: person)

    lines = write.lines.where(kind: "released")
    expect(lines.size).to eq(4)
    expect(lines.count(&:hands_off)).to eq(3)
    expect(lines.map(&:project_id).uniq).to eq([ project.id ])

    numbers = Agents::Numbers::PerProject.call(project_ids: [ project.id ], since: day.in_time_zone.beginning_of_day)
    expect(numbers.fetch(project.id).hands_off).to eq(lines.count(&:hands_off))
    expect(numbers.fetch(project.id).completed).to eq(lines.size)
  end

  it "keeps counting a ticket a person marked as released as without a person, and says a person marked it" do
    flow = released
    flow.probes.create!(kind: "deploy_smoke", bound_at: noon - 1.hour, closed_at: noon,
                        evidence: { "closed_by" => "human", "account_id" => person.id })

    line = write.lines.find_by!(kind: "released")
    expect(line).to have_attributes(hands_off: true, marked_by_person: true)
  end

  it "lists the plans and deliveries that passed with no person, each with its rule" do
    event(workflow, "plan_supporter_approved")
    event(workflow, Agents::Plans::FastLane::ACTION_APPROVED)
    event(workflow, "plan_council_approved")
    event(workflow, "autopilot_auto_approved")
    event(workflow, "plan_fast_lane_would_approve")

    lines = write.lines
    expect(lines.where(kind: "plan_approved").pluck(:phase)).to contain_exactly("supporter", "fast_lane", "council")
    expect(lines.where(kind: "delivery_approved").pluck(:phase)).to eq([ "auto_approve" ])
  end

  it "lists the work stopped that day with its phase and reason, and leaves it out of the waits" do
    workflow(planned_at: noon - 1.day, blocked_at: noon, blocked_phase: "autopilot", blocked_kind: "agent_blocked",
             blocked_reason: "The repository is not linked")

    summary = write
    expect(summary.lines.find_by!(kind: "blocked"))
      .to have_attributes(phase: "autopilot", reason: "The repository is not linked")
    expect(summary.lines.where(kind: "waiting")).to be_empty
  end

  it "adds the waits to a day that has news" do
    released
    workflow(triaged_at: noon - 2.days, planned_at: noon - 2.days)

    expect(kinds(write)).to eq(%w[released waiting])
    expect(write.lines.find_by!(kind: "waiting").phase).to eq("awaiting_approval")
  end

  it "counts as started the runs whose first attempt fell in the day, not a later re-triage" do
    fresh = workflow
    create(:agent_attempt, workflow: fresh, organization:, started_at: noon)
    old = workflow
    create(:agent_attempt, workflow: old, organization:, started_at: noon - 2.days)
    create(:agent_attempt, workflow: old, organization:, started_at: noon)

    expect(write.lines.where(kind: "started").pluck(:ticket_id)).to eq([ fresh.ticket_id ])
  end

  it "reads the day from midnight to midnight in Rome" do
    released(at: Time.zone.local(2026, 11, 29, 0, 5))
    released(at: Time.zone.local(2026, 11, 29, 23, 55))
    released(at: Time.zone.local(2026, 11, 30, 0, 5))
    released(at: Time.zone.local(2026, 11, 28, 23, 55))

    expect(write.lines.where(kind: "released").count).to eq(2)
  end

  it "keeps another organization's facts out" do
    other = create(:organization)
    released(project: create(:project, organization: other))
    released

    expect(write.lines.count).to eq(1)
    expect(write(other).lines.count).to eq(1)
    expect(Agents::DailySummary.where(organization:).sole.lines.sole.project_id).to eq(project.id)
  end

  it "writes one summary per day, and a second run leaves the first as it was" do
    released
    first = write
    released

    expect(write).to eq(first)
    expect(Agents::DailySummary.count).to eq(1)
    expect(first.lines.count).to eq(1)
  end

  it "reads the same day when it runs late: what happened after midnight waits for its own summary" do
    released
    released(at: Time.zone.local(2026, 11, 30, 10))
    travel 16.hours

    expect(write.lines.where(kind: "released").count).to eq(1)
  end

  it "lets the database refuse a second summary of the same day, past the validation too" do
    Agents::DailySummary.create!(organization:, day:)

    expect { Agents::DailySummary.insert_all!([ { organization_id: organization.id, day: } ]) }
      .to raise_error(ActiveRecord::RecordNotUnique)
  end

  it "returns the winner's summary when a concurrent run wrote it first" do
    released
    winner = Agents::DailySummary.create!(organization:, day:)
    writer = described_class.new(organization:, day:)
    allow(writer).to receive(:find).and_return(nil, winner)

    expect(writer.call).to eq(winner)
    expect(Agents::DailySummary.count).to eq(1)
  end
end
