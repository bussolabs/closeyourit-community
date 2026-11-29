# frozen_string_literal: true

require "rails_helper"

# CYRA-1196 — the 30 minutes after a release proved in production, watched for new errors: one alert per
# release, naming the ticket and the version, and a line in the ticket history.
RSpec.describe Agents::Workflows::ReleaseWatch do
  include ActiveJob::TestHelper

  let(:organization) { create(:organization) }
  let(:project) { create(:project, organization:) }
  let!(:owner) do
    create(:account).tap { |account| create(:membership, account:, organization:, role: :owner) }
  end
  let(:ticket) { create(:ticket, organization:, project:, with_agent_workflow: true) }
  let(:workflow) { ticket.agent_workflow }
  let(:released_at) { Time.zone.parse("2026-11-29 10:00:00") }
  let(:version) { "v0.30.0" }

  before do
    workflow.probes.create!(kind: "deploy_smoke", bound_at: released_at - 5.minutes, closed_at: released_at,
                            expected: { "version" => version, "sha" => "abc", "repo" => "bussolabs/x" })
    workflow.update!(completed_at: released_at, **described_class.open_attributes(released_at))
  end

  def error_at(at, environment: "production", group: create(:error_group, project:, first_seen_at: at))
    create(:error_event, group:, occurred_at: at, environment:)
    group
  end

  def sweep(at) = travel_to(at) { described_class.call }

  def history = ticket.events.where(action: described_class::ACTION)

  it "opens for 30 minutes from the release" do
    expect(workflow.reload.release_watch_ends_at).to eq(released_at + 30.minutes)
    expect(Agents::Workflow.release_watch_open).to include(workflow)
  end

  it "stays open, silent, while the window runs without new errors" do
    sweep(released_at + 5.minutes)

    expect(workflow.reload.release_watch_closed_at).to be_nil
    expect(Alerting::EvaluateJob).not_to have_been_enqueued
  end

  # AC-1, AC-4
  it "closes after 30 minutes without new errors and sends nothing" do
    sweep(released_at + 31.minutes)

    expect(workflow.reload).to have_attributes(release_watch_closed_at: be_present, release_watch_alerted_at: nil)
    expect(Alerting::EvaluateJob).not_to have_been_enqueued
    expect(history).to be_empty
  end

  # AC-2, AC-9
  it "asks for one alert with ticket and version when a new error appears 10 minutes later" do
    error = error_at(released_at + 10.minutes)

    sweep(released_at + 11.minutes)

    expect(Alerting::EvaluateJob).to have_been_enqueued.with(
      hash_including(event_type: "release_error_new", subject_type: "Agents::Workflow", subject_id: workflow.id,
                     project_id: project.id, environment: "production",
                     release: { "version" => version, "error_group_id" => error.id })
    )
    expect(workflow.reload).to have_attributes(release_watch_alerted_at: be_present, release_watch_closed_at: be_present)
    expect(history.sole.data).to include("version" => version, "error_group_id" => error.id, "error" => error.title)
  end

  # AC-5
  it "delivers an alert whose text names the ticket code and the released version" do
    create(:alerting_rule, organization:, event_type: :release_error_new)
    error_at(released_at + 10.minutes)

    perform_enqueued_jobs(only: Alerting::EvaluateJob) { sweep(released_at + 11.minutes) }

    notification = Alerting::Notification.where(account: owner, via: :in_app, event_type: :release_error_new).sole
    expect(notification.title).to include(ticket.code, version)
    expect(notification.body).to include("RuntimeError: boom")
  end

  # AC-3, AC-6
  it "does not count an error already seen in production before the release" do
    known = error_at(released_at - 2.days)
    error_at(released_at + 10.minutes, group: known)

    sweep(released_at + 31.minutes)

    expect(Alerting::EvaluateJob).not_to have_been_enqueued
    expect(workflow.reload.release_watch_alerted_at).to be_nil
  end

  # AC-7
  it "sends one alert per person and channel when three new errors appear" do
    create(:alerting_rule, organization:, event_type: :release_error_new)
    3.times { |minute| error_at(released_at + (5 + minute).minutes) }

    perform_enqueued_jobs(only: Alerting::EvaluateJob) do
      sweep(released_at + 10.minutes)
      sweep(released_at + 11.minutes)
    end

    counts = Alerting::Notification.where(event_type: :release_error_new).group(:account_id, :via).count
    expect(counts.values).to all(eq(1))
    expect(counts.keys).to include([ owner.id, "in_app" ])
    expect(history.count).to eq(1)
  end

  it "names the error whose first production event came first" do
    later = error_at(released_at + 12.minutes)
    first = error_at(released_at + 4.minutes)

    sweep(released_at + 13.minutes)

    expect(history.sole.data["error_group_id"]).to eq(first.id)
    expect(history.sole.data["error_group_id"]).not_to eq(later.id)
  end

  # AC-8
  it "ignores a new error 40 minutes after the release: the watch is over" do
    error_at(released_at + 40.minutes)

    sweep(released_at + 41.minutes)

    expect(Alerting::EvaluateJob).not_to have_been_enqueued
    expect(workflow.reload.release_watch_closed_at).to be_present
  end

  it "counts an error seen only in staging before as new for production" do
    group = error_at(released_at - 1.day, environment: "staging")
    error_at(released_at + 10.minutes, group:)

    sweep(released_at + 11.minutes)

    expect(history.sole.data["error_group_id"]).to eq(group.id)
  end

  it "leaves out resolved errors and errors of other projects" do
    error_at(released_at + 10.minutes, group: create(:error_group, :resolved, project:))
    error_at(released_at + 10.minutes, group: create(:error_group, project: create(:project, organization:)))

    sweep(released_at + 31.minutes)

    expect(Alerting::EvaluateJob).not_to have_been_enqueued
  end

  it "does nothing for a watch already closed" do
    workflow.update!(release_watch_closed_at: released_at + 1.minute)
    error_at(released_at + 10.minutes)

    sweep(released_at + 11.minutes)

    expect(Alerting::EvaluateJob).not_to have_been_enqueued
  end
end
