# frozen_string_literal: true

require "rails_helper"

# CYRA-1459 — a project that declares the merge as its proof closed the ticket when the release STARTED. Where the
# CI records the versions seen live, the ticket now waits for that. A failed release is redone once by the
# machines; the second failure leaves the ticket open and set aside, and nobody is called.
RSpec.describe "Release of a project with the merge as proof" do
  let(:organization) { create(:organization) }
  let(:project) { create(:project, organization:) }
  let!(:repository) { create(:github_repository, project:, full_name: "bussolabs/noon-rails") }
  let!(:done) { create(:ticket_status, :done, organization:) }
  let(:in_progress) { create(:ticket_status, :in_progress, organization:) }
  let(:ticket) { create(:ticket, organization:, project:, status: in_progress, with_agent_workflow: true) }
  let(:workflow) { pronta_per!(ticket.agent_workflow, "closer_production") }
  let(:sealed_sha) { "a" * 40 }
  let(:version) { "v0.89.0" }

  def live_release!(version: "v0.88.0", sha: "c" * 40, proved_at: 1.day.ago)
    project.releases.create!(version:, environment: "production", sha:, proved_at:)
  end

  def github(conclusion:, jobs: nil, tag: sealed_sha, runs: nil)
    jobs ||= [ { "name" => "ci / deploy-production", "conclusion" => conclusion == "success" ? "success" : "failure" },
               { "name" => "ci / smoke-prod", "conclusion" => conclusion == "success" ? "success" : "skipped" } ]
    instance_double(Github::Client, tag_commit: tag, workflow_run_jobs: jobs,
                                    tags: [ "v0.88.0", "v0.89.0-beta.1", version ], commit_contained?: false,
                                    workflow_runs: runs || [ { "id" => 7, "conclusion" => conclusion } ]).tap do |client|
      allow(Github::Client).to receive(:new).and_return(client)
    end
  end

  def deliver_release!
    commit_verificato!(workflow, sha: sealed_sha)
    assigned_version(workflow, "closer_staging", version: "v0.89.0-beta.1") unless
      Agents::ReleaseAssignment.exists?(workflow:, execution_phase: "closer_staging")
    assigned_version(workflow, "closer_production", version:, sha: sealed_sha)
    workflow.update!(closer_production_started_at: Time.current, closer_production_completed_at: Time.current)
    Agents::Probes::Bind.call(workflow:)
  end

  def observe(client, now: Time.current) = Agents::Probes::Observe.call(probe: workflow.probes.live.sole, client:, now:)

  it "keeps closing at the release when the project never recorded a version seen live" do
    live_release!(proved_at: nil)

    expect(deliver_release!).to be_err
    expect(workflow.probes).to be_empty
  end

  describe "when the project records the versions seen live" do
    before do
      live_release!
      deliver_release!
    end

    it "waits for the version instead of closing when the release starts" do
      expect(workflow.probes.live.sole).to have_attributes(kind: "deploy_smoke", asked_by_merge?: true)

      observe(github(conclusion: nil))

      expect(ticket.reload.status).to eq(in_progress)
    end

    it "closes the ticket once the version is live, with no new watch over the errors" do
      live_release!(version:, sha: sealed_sha, proved_at: Time.current)

      observe(github(conclusion: "success"))

      expect(ticket.reload.status).to eq(done)
      expect(workflow.reload).to have_attributes(completed_at: be_present, release_watch_ends_at: nil)
    end

    it "closes after an hour when the run put it live and only the record is missing" do
      observe(github(conclusion: "success"), now: 2.hours.from_now)

      expect(ticket.reload.status).to eq(done)
    end

    it "sends the first failed release back to the machines, without stopping" do
      observe(github(conclusion: "failure"))

      expect(workflow.reload).to have_attributes(blocked_at: nil, set_aside_at: nil, completed_at: nil)
      expect(workflow.ready_execution_phase).to eq("closer_staging")
      expect(workflow.probes.live).to be_empty
      expect(ticket.reload.status).to eq(in_progress)
    end

    it "sets the second failed release aside, with the ticket still open" do
      observe(github(conclusion: "failure"))
      workflow.reload.update!(closer_staging_started_at: 1.hour.ago, closer_staging_completed_at: 1.hour.ago)
      deliver_release!

      observe(github(conclusion: "failure"))

      expect(workflow.reload).to have_attributes(blocked_kind: "release_probe", set_aside_at: be_present, completed_at: nil)
      expect(ticket.reload.status).to eq(in_progress)
    end

    it "closes a release set aside when a later run puts it live" do
      observe(github(conclusion: "failure"))
      workflow.reload.update!(closer_staging_started_at: 1.hour.ago, closer_staging_completed_at: 1.hour.ago)
      deliver_release!
      observe(github(conclusion: "failure"))
      live_release!(version:, sha: sealed_sha, proved_at: Time.current)

      observe(github(conclusion: "success"))

      expect(ticket.reload.status).to eq(done)
      expect(workflow.reload).to have_attributes(completed_at: be_present, blocked_at: nil, set_aside_at: nil)
    end

    it "sets the release aside when the versions cannot be read, instead of calling a person" do
      client = github(conclusion: "failure")
      allow(client).to receive(:tags).and_raise(Github::Client::Error.new("down", code: "R502-GITHUB-001"))

      observe(client)

      expect(workflow.reload).to have_attributes(blocked_at: be_present, set_aside_at: be_present)
    end

    it "keeps waiting past the hour while the run is still going" do
      client = github(conclusion: nil, runs: [ { "id" => 7, "conclusion" => nil } ],
                      jobs: [ { "name" => "ci / test", "conclusion" => nil } ])

      observe(client, now: 2.hours.from_now)

      expect(workflow.reload.blocked_at).to be_nil
      expect(workflow.probes.live.sole.last_error_code).to eq("release_running")
    end

    it "does not take an older failed run as final while another one is still going" do
      client = github(conclusion: nil, runs: [ { "id" => 7, "conclusion" => "failure" }, { "id" => 8, "conclusion" => nil } ])

      observe(client)

      expect(workflow.probes.live.sole.last_error_code).to eq("release_running")
    end

    it "redoes a release whose tag never appeared within the hour" do
      observe(github(conclusion: nil, tag: nil), now: 2.hours.from_now)

      expect(workflow.reload.ready_execution_phase).to eq("closer_staging")
    end
  end
end
