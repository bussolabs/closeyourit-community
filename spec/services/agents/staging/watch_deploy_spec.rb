# frozen_string_literal: true

require "rails_helper"

# CYRA-1366 — with the trial-release rule off the merge opens production, and the trial release is watched
# until production starts: a failed or cancelled one stops the work, one never seen stops nothing.
RSpec.describe Agents::Staging::WatchDeploy do
  let(:organization) { create(:organization) }
  let(:project) { create(:project, organization:) }
  let!(:repository) do
    create(:github_repository, project:, full_name: "bussolabs/closeyourit-rails", default_branch: "main")
  end
  let(:ticket) { create(:ticket, organization:, project:, with_agent_workflow: true) }
  let(:workflow) do
    ticket.agent_workflow.tap do |w|
      w.update!(triage_started_at: 5.hours.ago, triaged_at: 4.hours.ago, planned_at: 4.hours.ago,
                approved_at: 3.hours.ago, autopilot_started_at: 3.hours.ago,
                autopilot_completed_at: 2.hours.ago, candidate_verified_at: 2.hours.ago,
                autopilot_approved_at: 2.hours.ago, closer_staging_started_at: 40.minutes.ago,
                closer_staging_completed_at: 30.minutes.ago, closer_staging_verified_at: 29.minutes.ago,
                closer_staging_next_check_at: 1.minute.ago, ticket_snapshot_digest: "snapshot")
    end
  end
  let!(:candidate) do
    create(:agent_delivery_candidate, :verified_passing, workflow:, organization:, repository:,
                                      repository_full_name: "bussolabs/closeyourit-rails",
                                      head_sha: "a" * 40, base_ref: "main").tap do |row|
      workflow.update!(review_candidate: row)
    end
  end

  before do
    create(:agent_attempt, workflow:, organization:, phase: "closer_staging", status: :approved,
                           result: { "code" => ticket.code, "state" => "staging-released",
                                     "tag" => "v1.0.0-beta.1", "commit" => "b" * 40 })
  end

  def job(name, conclusion) = { "name" => name, "conclusion" => conclusion }

  def client_with_runs(runs)
    instance_double(Github::Client).tap do |client|
      allow(client).to receive(:workflow_runs).and_return(runs.map { |id, conclusion, _| { "head_sha" => "b" * 40, "id" => id, "conclusion" => conclusion } })
      runs.each do |id, _, jobs|
        allow(client).to receive(:workflow_run_jobs).with(anything, anything, id, filter: "all").and_return(jobs)
      end
    end
  end

  let(:green_jobs) { [ job("ci / deploy-staging", "success"), job("ci / smoke-staging", "success") ] }
  let(:failed_jobs) { [ job("ci / deploy-staging", "success"), job("ci / smoke-staging", "failure") ] }
  let(:cancelled_jobs) { [ job("ci / deploy-staging", "cancelled"), job("ci / smoke-staging", "skipped") ] }

  # AC-3 — rule off, the trial release failed after the merge: the work stops and the card says so.
  it "stops the work before production when the trial release failed" do
    expect(project.staging_deploy_proof?).to be(false)

    described_class.call(workflow:, client: client_with_runs([ [ 1, "failure", failed_jobs ] ]))

    expect(workflow.reload).to have_attributes(blocked_kind: "staging_deploy", blocked_phase: "closer_production",
                                               closer_staging_next_check_at: nil)
    expect(workflow.ready_execution_phase).to be_nil
    stopped = I18n.with_locale(:it) do
      Member::AutomationSummary.new(workflow:, attempts: [], decides: true, cto_name: "Alessio").stopped
    end
    expect(stopped).to eq(I18n.t("member.tickets.automation.summary.stopped.staging_deploy.failed", locale: :it))
  end

  it "stops the work on a cancelled trial release too" do
    described_class.call(workflow:, client: client_with_runs([ [ 1, "cancelled", cancelled_jobs ] ]))

    expect(workflow.reload.blocked_kind).to eq("staging_deploy")
  end

  it "lets production go when another run on the same commit went fine" do
    client = client_with_runs([ [ 1, "cancelled", cancelled_jobs ], [ 2, "success", green_jobs ] ])

    described_class.call(workflow:, client:)

    expect(workflow.reload).to have_attributes(blocked_at: nil, closer_staging_next_check_at: nil)
    expect(workflow.ready_execution_phase).to eq("closer_production")
  end

  it "looks again in three minutes while the trial release is running" do
    described_class.call(workflow:, client: client_with_runs([]))

    expect(workflow.reload.blocked_at).to be_nil
    expect(workflow.closer_staging_next_check_at).to be_within(5.seconds).of(3.minutes.from_now)
  end

  # One never seen stops nothing: a project without a trial release keeps going to production.
  it "stops looking, without stopping the work, once the window is over" do
    workflow.update!(closer_staging_completed_at: 91.minutes.ago)

    described_class.call(workflow:, client: client_with_runs([]))

    expect(workflow.reload).to have_attributes(blocked_at: nil, closer_staging_next_check_at: nil)
  end

  it "looks again later when GitHub cannot be read" do
    client = instance_double(Github::Client)
    allow(client).to receive(:workflow_runs).and_raise(Github::Client::Error.new("boom", code: "github_timeout"))

    described_class.call(workflow:, client:)

    expect(workflow.reload.blocked_at).to be_nil
    expect(workflow.closer_staging_next_check_at).to be > Time.current
  end

  # CYRA-1424 — with a staging channel the wait before production counts from the trial release: the watch
  # records when it went through, and one that fails or never comes stops the work.
  describe "with a staging channel" do
    before do
      staging = create(:environment, organization:, code: "staging")
      project.environments << staging
      repository.update!(staging_environment: staging)
    end

    def done(name, at) = job(name, "success").merge("completed_at" => at)

    def released_jobs(deploy, smoke) = [ done("ci / deploy-staging", deploy), done("ci / smoke-staging", smoke) ]

    def reason = Agents::Workflows::ProductionHold.reason(workflow.reload, now: Time.current)

    it "keeps watching before asking for approval and resumes after an authorized unblock" do
      project.update!(production_approval_required: true)
      expect(Agents::Workflows::RequestProductionApproval.call(workflow:)).to be(false)
      described_class.call(workflow:, client: client_with_runs([ [ 1, "cancelled", cancelled_jobs ] ]))
      expect(workflow.reload.blocked_kind).to eq("staging_deploy")

      Agents::Workflows::Unblock.call(workflow:, actor: nil, by_supporter: true)
      expect(workflow.reload).to have_attributes(blocked_at: nil, closer_staging_next_check_at: be_present)
      jobs = released_jobs(5.minutes.ago.iso8601, 4.minutes.ago.iso8601)
      described_class.call(workflow:, client: client_with_runs([ [ 2, "success", jobs ] ]))
      expect(workflow.reload.blocked_kind).to eq("production_approval")
    end

    it "allows a late release after unblock and still counts from the smoke check" do
      workflow.update!(closer_staging_completed_at: 2.hours.ago)
      finished = 5.minutes.ago.utc.change(usec: 0)
      jobs = released_jobs((finished - 1.minute).iso8601, finished.iso8601)
      described_class.call(workflow:, client: client_with_runs([ [ 1, "success", jobs ] ]))
      expect(workflow.reload.blocked_kind).to eq("staging_deploy")

      Agents::Workflows::Unblock.call(workflow:, actor: nil, by_supporter: true)
      described_class.call(workflow:, client: client_with_runs([ [ 1, "success", jobs ] ]))
      expect(workflow.reload).to have_attributes(blocked_at: nil, closer_staging_deployed_at: finished)
    end

    it "waits another ninety minutes after unblock without inventing a release" do
      workflow.update!(closer_staging_completed_at: 2.hours.ago)
      described_class.call(workflow:, client: client_with_runs([]))
      Agents::Workflows::Unblock.call(workflow:, actor: nil, by_supporter: true)
      deadline = workflow.reload.closer_staging_next_check_at + 90.minutes
      described_class.call(workflow:, client: client_with_runs([]), now: deadline - 1.second)
      expect(workflow.reload).to have_attributes(blocked_at: nil, closer_staging_deployed_at: nil)
      described_class.call(workflow:, client: client_with_runs([]), now: deadline)
      expect(workflow.reload.blocked_reason).to include("staging_not_deployed")
    end

    it "discards an overdue response from before a concurrent unblock" do
      workflow.update!(closer_staging_completed_at: 2.hours.ago)
      client = client_with_runs([])
      allow(client).to receive(:workflow_runs) do
        other = Agents::Workflow.find(workflow.id)
        described_class.call(workflow: other, client: client_with_runs([]))
        Agents::Workflows::Unblock.call(workflow: other, actor: nil, by_supporter: true)
        []
      end

      described_class.call(workflow:, client:)
      expect(workflow.reload).to have_attributes(blocked_at: nil, closer_staging_next_check_at: be_present)
    end

    it "stops at exactly ninety minutes without a release" do
      described_class.call(workflow:, client: client_with_runs([]), now: workflow.closer_staging_completed_at + 90.minutes)
      expect(workflow.reload.blocked_reason).to include("staging_not_deployed")
    end

    it "records the end of the smoke check as the time of the trial release" do
      smoke = 5.minutes.ago.utc.change(usec: 0)
      client = client_with_runs([ [ 1, "success", released_jobs((smoke - 195.seconds).iso8601, smoke.iso8601) ] ])

      described_class.call(workflow:, client:)

      expect(workflow.reload).to have_attributes(closer_staging_deployed_at: smoke,
                                                 closer_staging_next_check_at: nil, blocked_at: nil)
    end

    # A slow CI: the release lands long after the merge, and the wait counts from GitHub's time, not the check's.
    it "keeps looking while the CI is slow, then records GitHub's time" do
      described_class.call(workflow:, client: client_with_runs([ [ 1, nil, [ job("ci / deploy-staging", nil) ] ] ]))
      expect(workflow.reload).to have_attributes(closer_staging_deployed_at: nil, blocked_at: nil)
      expect(reason).to eq(reason: Agents::Workflows::ProductionHold::STAGING_DEPLOY)

      finished = 2.minutes.ago.utc.change(usec: 0)
      client = client_with_runs([ [ 1, "success", released_jobs((finished - 1.minute).iso8601, finished.iso8601) ] ])
      described_class.call(workflow: workflow.reload, client:, now: 10.minutes.from_now)

      expect(workflow.reload.closer_staging_deployed_at).to eq(finished)
      expect(reason).to eq(reason: "staging_soak", until: finished + Agents::Workflows::ProductionHold::DEFAULT_HOURS.hours)
    end

    it "preserves the first confirmation against stale and repeated checks" do
      stale = Agents::Workflow.find(workflow.id)
      first = 8.minutes.ago.change(usec: 0)
      jobs = released_jobs((first - 1.minute).iso8601, first.iso8601)
      described_class.call(workflow:, client: client_with_runs([ [ 1, "success", jobs ] ]))
      deadline = reason

      described_class.call(workflow: stale, client: client_with_runs([ [ 2, "failure", failed_jobs ] ]))
      described_class.call(workflow: workflow.reload, client: client_with_runs([]), now: 3.hours.from_now)
      expect(workflow.reload).to have_attributes(closer_staging_deployed_at: first, blocked_at: nil)
      expect(reason).to eq(deadline)
    end

    it "counts the first of two trial releases of the same commit" do
      first = 20.minutes.ago.utc.change(usec: 0)
      second = 2.minutes.ago.utc.change(usec: 0)
      client = client_with_runs([ [ 1, "success", released_jobs((second - 2.minutes).iso8601, second.iso8601) ],
                                  [ 2, "success", released_jobs((first - 3.minutes).iso8601, first.iso8601) ] ])

      described_class.call(workflow:, client:)

      expect(workflow.reload.closer_staging_deployed_at).to eq(first)
    end

    it "stops the work when the trial release failed" do
      described_class.call(workflow:, client: client_with_runs([ [ 1, "failure", failed_jobs ] ]))

      expect(workflow.reload).to have_attributes(blocked_kind: "staging_deploy", blocked_phase: "closer_production",
                                                 closer_staging_deployed_at: nil)
    end

    # AC-3 — none came within 90 minutes: the work stops and says the trial release never arrived.
    it "stops the work when no trial release came within 90 minutes" do
      workflow.update!(closer_staging_completed_at: 90.minutes.ago - 1.second)

      described_class.call(workflow:, client: client_with_runs([]))

      expect(workflow.reload).to have_attributes(blocked_kind: "staging_deploy", blocked_phase: "closer_production",
                                                 closer_staging_last_error_code: "staging_not_deployed")
      expect(workflow.ready_execution_phase).to be_nil
      stopped = I18n.with_locale(:it) do
        Member::AutomationSummary.new(workflow:, attempts: [], decides: true, cto_name: "Alessio").stopped
      end
      expect(stopped).to eq(I18n.t("member.tickets.automation.summary.stopped.staging_deploy.missing", locale: :it))
    end

    # A release of another commit is not this work's proof: only the declared commit is read.
    it "does not take the trial release of another commit" do
      client = instance_double(Github::Client)
      expect(client).to receive(:workflow_runs).with(repository.github_installation_id, repository.full_name, "b" * 40)
        .and_return([ { "head_sha" => "c" * 40, "id" => 9, "conclusion" => "success" } ])
      allow(client).to receive(:workflow_run_jobs).and_return(released_jobs(5.minutes.ago.iso8601, 4.minutes.ago.iso8601))

      described_class.call(workflow:, client:)

      expect(client).not_to have_received(:workflow_run_jobs)
      expect(workflow.reload).to have_attributes(closer_staging_deployed_at: nil, blocked_at: nil)
      expect(workflow.closer_staging_next_check_at).to be > Time.current
      expect(reason).to eq(reason: Agents::Workflows::ProductionHold::STAGING_DEPLOY)
    end

    # A trial release read while another one was declared (the work went back to staging) proves nothing.
    it "does not record a release read for a commit no longer declared" do
      client = client_with_runs([ [ 1, "success", released_jobs(5.minutes.ago.iso8601, 4.minutes.ago.iso8601) ] ])
      allow(client).to receive(:workflow_runs) do
        create(:agent_attempt, workflow:, organization:, phase: "closer_staging", status: :approved,
                               result: { "code" => ticket.code, "state" => "staging-released",
                                         "tag" => "v1.0.0-beta.2", "commit" => "d" * 40 })
        [ { "head_sha" => "b" * 40, "id" => 1, "conclusion" => "success" } ]
      end

      described_class.call(workflow:, client:)

      expect(workflow.reload.closer_staging_deployed_at).to be_nil
    end

    # A stale answer about the old commit, read while the work went back to staging and its new commit was
    # verified, must not stop, re-arm or record anything on the new one.
    def declare_newer_commit_while_reading(client, answer)
      allow(client).to receive(:workflow_runs) do
        create(:agent_attempt, workflow:, organization:, phase: "closer_staging", status: :approved,
                               result: { "code" => ticket.code, "state" => "staging-released",
                                         "tag" => "v1.0.0-beta.2", "commit" => "d" * 40 })
        Agents::Workflow.find(workflow.id).update!(closer_staging_next_check_at: 7.minutes.from_now,
                                                   closer_staging_last_error_code: nil)
        answer
      end
    end

    it "does not stop the newer commit on a failure read for the old one" do
      client = client_with_runs([ [ 1, "failure", failed_jobs ] ])
      declare_newer_commit_while_reading(client, [ { "head_sha" => "b" * 40, "id" => 1, "conclusion" => "failure" } ])

      described_class.call(workflow:, client:)

      expect(workflow.reload).to have_attributes(blocked_at: nil, closer_staging_last_error_code: nil,
                                                 closer_staging_deployed_at: nil)
      expect(workflow.closer_staging_next_check_at).to be_within(5.seconds).of(7.minutes.from_now)
    end

    it "does not re-arm the newer commit on a pending answer read for the old one" do
      client = client_with_runs([])
      declare_newer_commit_while_reading(client, [])

      described_class.call(workflow:, client:)

      expect(workflow.reload.closer_staging_next_check_at).to be_within(5.seconds).of(7.minutes.from_now)
    end

    # Finding: the window is about when the release went through, not when it was read.
    it "records a release finished within the window even when read after it" do
      workflow.update!(closer_staging_completed_at: 100.minutes.ago)
      finished = (100.minutes.ago + 89.minutes).utc.change(usec: 0)
      client = client_with_runs([ [ 1, "success", released_jobs((finished - 1.minute).iso8601, finished.iso8601) ] ])

      described_class.call(workflow:, client:)

      expect(workflow.reload).to have_attributes(blocked_at: nil, closer_staging_deployed_at: finished)
    end

    it "stops the work when the release went through only past the window" do
      completed = 100.minutes.ago.utc.change(usec: 0)
      workflow.update!(closer_staging_completed_at: completed)
      finished = completed + 91.minutes
      client = client_with_runs([ [ 1, "success", released_jobs((finished - 1.minute).iso8601, finished.iso8601) ] ])

      described_class.call(workflow:, client:)

      expect(workflow.reload).to have_attributes(blocked_kind: "staging_deploy", closer_staging_deployed_at: nil,
                                                 closer_staging_last_error_code: "staging_deploy_late")
      stopped = Member::AutomationSummary.new(workflow:, attempts: [], decides: true, cto_name: "Alessio").stopped
      expect(stopped).to eq(I18n.t("member.tickets.automation.summary.stopped.staging_deploy.late"))
    end

    # Finding: a release without GitHub's time is asked again, never stamped with the time of the check.
    it "asks again when GitHub does not say when the release finished, and never records the check's time" do
      described_class.call(workflow:, client: client_with_runs([ [ 1, "success", green_jobs ] ]))

      expect(workflow.reload).to have_attributes(closer_staging_deployed_at: nil, blocked_at: nil,
                                                 closer_staging_last_error_code: "staging_deploy_untimed")
      expect(workflow.closer_staging_next_check_at).to be_within(5.seconds).of(3.minutes.from_now)
      expect(reason).to eq(reason: Agents::Workflows::ProductionHold::STAGING_DEPLOY)
    end

    it "stops a release still without its time at the second answer past the window" do
      workflow.update!(closer_staging_completed_at: 2.hours.ago)
      client = client_with_runs([ [ 1, "success", green_jobs ] ])

      described_class.call(workflow:, client:)
      expect(workflow.reload).to have_attributes(blocked_at: nil, closer_staging_deployed_at: nil)

      described_class.call(workflow:, client:)
      expect(workflow.reload).to have_attributes(blocked_kind: "staging_deploy", closer_staging_deployed_at: nil,
                                                 closer_staging_last_error_code: "staging_deploy_untimed")
    end

    it "looks again when GitHub cannot be read, and stops only after a second failed read past the window" do
      client = instance_double(Github::Client)
      allow(client).to receive(:workflow_runs).and_raise(Github::Client::Error.new("boom", code: "github_timeout"))
      workflow.update!(closer_staging_completed_at: 2.hours.ago)

      described_class.call(workflow:, client:)
      expect(workflow.reload).to have_attributes(blocked_at: nil, closer_staging_last_error_code: "staging_deploy_unreadable")

      described_class.call(workflow:, client:)
      expect(workflow.reload).to have_attributes(blocked_kind: "staging_deploy",
                                                 closer_staging_last_error_code: "staging_deploy_unreadable")
    end

    it "keeps room for both due checks and old releases even when either could fill the batch" do
      stub_const("Agents::StagingProofJob::BATCH", 2)
      workflow.update!(closer_staging_next_check_at: 5.minutes.ago)
      others = [ 1.minute.ago, nil, nil ].map do |next_check|
        other = create(:ticket, organization:, project:, with_agent_workflow: true).agent_workflow
        other.update!(closer_staging_completed_at: 1.hour.ago, closer_staging_verified_at: 50.minutes.ago,
                      closer_staging_next_check_at: next_check)
        other
      end

      records = Agents::StagingProofJob.new.send(:deploy_watch_records)
      expect(records.size).to eq(2)
      expect(records.first).to eq(workflow)
      expect(others.last(2)).to include(records.last)
    end

    # R-1 — work verified before this rule, with no check armed: the watch reads its past release from GitHub.
    it "picks up work verified long ago and reads its trial release before calling it late" do
      completed = 1.day.ago.utc.change(usec: 0)
      workflow.update!(closer_staging_completed_at: completed, closer_staging_verified_at: completed,
                       closer_staging_next_check_at: nil)
      finished = completed + 12.minutes
      client = client_with_runs([ [ 1, "success", released_jobs((finished - 3.minutes).iso8601, finished.iso8601) ] ])
      allow(Github::Client).to receive(:new).and_return(client)

      expect(Agents::StagingProofJob.new.send(:deploy_watch_records)).to include(workflow)
      Agents::StagingProofJob.new.send(:watch_deploys)

      expect(workflow.reload).to have_attributes(blocked_at: nil, closer_staging_deployed_at: finished)
      expect(Agents::StagingProofJob.new.send(:deploy_watch_records)).not_to include(workflow)
    end
  end

  # CYRA-1424 — a project without a staging channel is never picked up again once the watch stopped.
  it "does not pick up again, without a staging channel, work whose watch stopped" do
    workflow.update!(closer_staging_next_check_at: nil)

    expect(described_class.watching?(workflow)).to be(false)
    expect(Agents::StagingProofJob.new.send(:deploy_watch_records)).not_to include(workflow)
  end

  it "leaves alone a release whose production already started" do
    workflow.update!(closer_production_started_at: 1.minute.ago)
    client = instance_double(Github::Client)
    allow(client).to receive(:workflow_runs)

    described_class.call(workflow:, client:)

    expect(workflow.reload.blocked_at).to be_nil
    expect(client).not_to have_received(:workflow_runs)
  end
end
