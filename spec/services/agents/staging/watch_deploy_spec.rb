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

  # CYRA-1427 AC-3 — a project without staging keeps the old watch: once its release is seen, it stops looking
  # and never rebuilds a history, nor needs a full check of it.
  it "does not keep watching, without a staging channel, a release already seen" do
    client = client_with_runs([ [ 1, "success", green_jobs ] ])
    allow(client).to receive(:repository_workflow_runs)

    described_class.call(workflow:, client:)
    expect(workflow.reload).to have_attributes(closer_staging_next_check_at: nil, staging_history_checked_at: nil)
    expect(described_class.watching?(workflow)).to be(false)
    expect(client).not_to have_received(:repository_workflow_runs)
    expect(Agents::Workflows::ProductionHold.reason(workflow, now: 3.hours.from_now)).to be_nil
  end

  # CYRA-1424 — with a staging channel the wait before production counts from the trial release: the watch
  # records when it went through, and one that fails or never comes stops the work.
  # CYRA-1427 — and every check rebuilds the whole history of the trial releases on staging, from the jobs the
  # webhook saved plus the ones GitHub never announced, until production starts.
  describe "with a staging channel" do
    let(:declared) { "b" * 40 }
    # What GitHub answers to «does this release's commit contain the declared one?».
    let(:contains) { {} }
    # The runs GitHub lists for the repository, and the jobs of each: the deliveries that never arrived.
    let(:listed) { [] }
    let(:listed_jobs) { {} }

    before do
      staging = create(:environment, organization:, code: "staging")
      project.environments << staging
      repository.update!(staging_environment: staging)
    end

    def github(complete: true)
      instance_double(Github::Client).tap do |client|
        allow(client).to receive(:repository_workflow_runs) { { runs: listed, complete: } }
        allow(client).to receive(:workflow_run_jobs) { |_, _, id, **| listed_jobs.fetch(id, []) }
        allow(client).to receive(:commit_contained?) { |_, _, base, _| contains.fetch(base) }
        allow(client).to receive(:tags).and_return([])
      end
    end

    def step(run_id:, attempt:, index:, name:, sha:, conclusion:, at:)
      { "id" => (run_id * 100) + (attempt * 10) + index, "run_id" => run_id, "run_attempt" => attempt,
        "head_sha" => sha, "name" => name, "workflow_name" => "release", "conclusion" => conclusion,
        "created_at" => (at - 10.minutes).utc.iso8601, "completed_at" => at.utc.iso8601 }
    end

    # The two steps of one run attempt: the deploy, then the smoke check that ends it at `finished`.
    def release_jobs(run_id, sha, finished, smoke: "success", deploy: "success", attempt: 1)
      [ step(run_id:, attempt:, index: 1, name: "ci / deploy-staging", sha:, conclusion: deploy, at: finished - 3.minutes),
        step(run_id:, attempt:, index: 2, name: "ci / smoke-staging", sha:, conclusion: smoke, at: finished) ]
    end

    # The webhook delivered the run's jobs.
    def delivered(run_id, sha, finished, **)
      release_jobs(run_id, sha, finished, **).each { |job| Github::RecordCiJobRun.call(repository:, job:) }
    end

    # GitHub ran it, but its deliveries never arrived: only GitHub's list knows it.
    def undelivered(run_id, sha, finished, **)
      listed << { "id" => run_id, "run_attempt" => 1, "status" => "completed" }
      listed_jobs[run_id] = release_jobs(run_id, sha, finished, **)
    end

    def reason(now: Time.current) = Agents::Workflows::ProductionHold.reason(workflow.reload, now:)

    def check(now: Time.current, client: github) = described_class.call(workflow: workflow.reload, client:, now:)

    def at(clock) = Time.zone.parse("2026-12-15 #{clock}:00 UTC")

    # The night of the ticket: delivered at 01:00, the 90-minute window ends at 02:30.
    def night!
      workflow.update!(closer_staging_completed_at: at("01:00"), closer_staging_verified_at: at("01:05"))
    end

    it "keeps watching before asking for approval and resumes after an authorized unblock" do
      project.update!(production_approval_required: true)
      expect(Agents::Workflows::RequestProductionApproval.call(workflow:)).to be(false)
      delivered(1, declared, 10.minutes.ago, deploy: "cancelled", smoke: "skipped")
      check
      expect(workflow.reload.blocked_kind).to eq("staging_deploy")

      Agents::Workflows::Unblock.call(workflow:, actor: nil, by_supporter: true)
      expect(workflow.reload).to have_attributes(blocked_at: nil, closer_staging_next_check_at: be_present)
      delivered(2, declared, 4.minutes.ago)
      check
      expect(workflow.reload.blocked_kind).to eq("production_approval")
    end

    it "allows a late release after unblock and still counts from the smoke check" do
      workflow.update!(closer_staging_completed_at: 2.hours.ago)
      finished = 5.minutes.ago.utc.change(usec: 0)
      delivered(1, declared, finished)
      check
      expect(workflow.reload.blocked_kind).to eq("staging_deploy")
      expect(workflow.closer_staging_last_error_code).to eq("staging_deploy_late")

      Agents::Workflows::Unblock.call(workflow:, actor: nil, by_supporter: true)
      check
      expect(workflow.reload).to have_attributes(blocked_at: nil, closer_staging_deployed_at: finished)
    end

    it "waits another ninety minutes after unblock without inventing a release" do
      workflow.update!(closer_staging_completed_at: 2.hours.ago)
      check
      Agents::Workflows::Unblock.call(workflow:, actor: nil, by_supporter: true)
      deadline = workflow.reload.closer_staging_next_check_at + 90.minutes
      check(now: deadline - 1.second)
      expect(workflow.reload).to have_attributes(blocked_at: nil, closer_staging_deployed_at: nil)
      check(now: deadline)
      expect(workflow.reload.blocked_reason).to include("staging_not_deployed")
    end

    it "discards an overdue response from before a concurrent unblock" do
      workflow.update!(closer_staging_completed_at: 2.hours.ago)
      client = github
      allow(client).to receive(:repository_workflow_runs) do
        other = Agents::Workflow.find(workflow.id)
        described_class.call(workflow: other, client: github)
        Agents::Workflows::Unblock.call(workflow: other, actor: nil, by_supporter: true)
        { runs: [], complete: true }
      end

      described_class.call(workflow:, client:)
      expect(workflow.reload).to have_attributes(blocked_at: nil, closer_staging_next_check_at: be_present)
    end

    it "stops at exactly ninety minutes without a release" do
      check(now: workflow.closer_staging_completed_at + 90.minutes)
      expect(workflow.reload.blocked_reason).to include("staging_not_deployed")
    end

    it "records the end of the smoke check as the time of the trial release, and keeps watching" do
      smoke = 5.minutes.ago.utc.change(usec: 0)
      delivered(1, declared, smoke)

      check

      expect(workflow.reload).to have_attributes(closer_staging_deployed_at: smoke, blocked_at: nil,
                                                 staging_history_checked_at: be_within(5.seconds).of(Time.current))
      expect(workflow.closer_staging_next_check_at).to be_within(5.seconds).of(3.minutes.from_now)
      expect(described_class.watching?(workflow)).to be(true)
    end

    # A slow CI: the release lands long after the merge, and the wait counts from GitHub's time, not the check's.
    it "keeps looking while the CI is slow, then records GitHub's time" do
      check
      expect(workflow.reload).to have_attributes(closer_staging_deployed_at: nil, blocked_at: nil)
      expect(reason).to eq(reason: Agents::Workflows::ProductionHold::STAGING_DEPLOY)

      finished = 2.minutes.ago.utc.change(usec: 0)
      delivered(1, declared, finished)
      check(now: 10.minutes.from_now)

      expect(workflow.reload.closer_staging_deployed_at).to eq(finished)
      expect(reason).to eq(reason: "staging_soak", until: finished + Agents::Workflows::ProductionHold::DEFAULT_HOURS.hours)
    end

    # AC-3 — duplicates: a delivery GitHub repeated is one row, and two releases of the same commit keep the
    # start at the first one.
    it "counts the first of two trial releases of the same commit, and a repeated delivery once" do
      first = 20.minutes.ago.utc.change(usec: 0)
      second = 2.minutes.ago.utc.change(usec: 0)
      delivered(2, declared, second)
      delivered(1, declared, first)
      delivered(1, declared, first)

      check

      expect(Github::CiJobRun.count).to eq(4)
      expect(workflow.reload.closer_staging_deployed_at).to eq(first)
    end

    it "takes a re-run attempt of the same run as one more release, not as a reset" do
      first = 20.minutes.ago.utc.change(usec: 0)
      delivered(1, declared, first)
      delivered(1, declared, 2.minutes.ago, attempt: 2)

      check

      expect(workflow.reload.closer_staging_deployed_at).to eq(first)
    end

    it "stops the work when the trial release failed" do
      delivered(1, declared, 4.minutes.ago, smoke: "failure")

      check

      expect(workflow.reload).to have_attributes(blocked_kind: "staging_deploy", blocked_phase: "closer_production",
                                                 closer_staging_deployed_at: nil,
                                                 closer_staging_last_error_code: "staging_run_failed")
    end

    # AC-3 — none came within 90 minutes: the work stops and says the trial release never arrived.
    it "stops the work when no trial release came within 90 minutes" do
      workflow.update!(closer_staging_completed_at: 90.minutes.ago - 1.second)

      check

      expect(workflow.reload).to have_attributes(blocked_kind: "staging_deploy", blocked_phase: "closer_production",
                                                 closer_staging_last_error_code: "staging_not_deployed")
      expect(workflow.ready_execution_phase).to be_nil
      stopped = I18n.with_locale(:it) do
        Member::AutomationSummary.new(workflow:, attempts: [], decides: true, cto_name: "Alessio").stopped
      end
      expect(stopped).to eq(I18n.t("member.tickets.automation.summary.stopped.staging_deploy.missing", locale: :it))
    end

    # A release of another commit that does not contain the work is not this work's proof.
    it "does not take the trial release of a commit without the work" do
      contains["c" * 40] = false
      delivered(9, "c" * 40, 4.minutes.ago)

      check

      expect(workflow.reload).to have_attributes(closer_staging_deployed_at: nil, blocked_at: nil)
      expect(workflow.closer_staging_next_check_at).to be > Time.current
      expect(reason).to eq(reason: Agents::Workflows::ProductionHold::STAGING_DEPLOY)
    end

    # A later version built on top of the work holds it too: the wait starts from it.
    it "takes the trial release of a later commit that contains the work" do
      contains["e" * 40] = true
      finished = 4.minutes.ago.utc.change(usec: 0)
      delivered(9, "e" * 40, finished)

      check

      expect(workflow.reload.closer_staging_deployed_at).to eq(finished)
    end

    # R-5 — GitHub no longer knows the commit: the release counts as one without the work.
    it "counts a release whose commit GitHub no longer knows as one without the work" do
      delivered(1, declared, 20.minutes.ago)
      delivered(2, "f" * 40, 5.minutes.ago)
      client = github
      allow(client).to receive(:commit_contained?)
        .and_raise(Github::Client::Error.new("gone", code: "R404-GITHUB-010", status: :not_found))

      check(client:)

      expect(workflow.reload).to have_attributes(closer_staging_deployed_at: nil, blocked_at: nil,
                                                 closer_staging_last_error_code: "staging_deploy_replaced")
    end

    # A trial release read while another one was declared (the work went back to staging) proves nothing.
    it "does not record a release read for a commit no longer declared" do
      delivered(1, declared, 4.minutes.ago)
      client = github
      allow(client).to receive(:repository_workflow_runs) do
        create(:agent_attempt, workflow:, organization:, phase: "closer_staging", status: :approved,
                               result: { "code" => ticket.code, "state" => "staging-released",
                                         "tag" => "v1.0.0-beta.2", "commit" => "d" * 40 })
        { runs: [], complete: true }
      end

      check(client:)

      expect(workflow.reload.closer_staging_deployed_at).to be_nil
    end

    # A stale answer about the old commit, read while the work went back to staging and its new commit was
    # verified, must not stop, re-arm or record anything on the new one.
    def declare_newer_commit_while_reading(client)
      allow(client).to receive(:repository_workflow_runs) do
        create(:agent_attempt, workflow:, organization:, phase: "closer_staging", status: :approved,
                               result: { "code" => ticket.code, "state" => "staging-released",
                                         "tag" => "v1.0.0-beta.2", "commit" => "d" * 40 })
        Agents::Workflow.find(workflow.id).update!(closer_staging_next_check_at: 7.minutes.from_now,
                                                   closer_staging_last_error_code: nil)
        { runs: [], complete: true }
      end
    end

    it "does not stop the newer commit on a failure read for the old one" do
      delivered(1, declared, 4.minutes.ago, smoke: "failure")
      client = github
      declare_newer_commit_while_reading(client)

      check(client:)

      expect(workflow.reload).to have_attributes(blocked_at: nil, closer_staging_last_error_code: nil,
                                                 closer_staging_deployed_at: nil)
      expect(workflow.closer_staging_next_check_at).to be_within(5.seconds).of(7.minutes.from_now)
    end

    it "does not re-arm the newer commit on a pending answer read for the old one" do
      client = github
      declare_newer_commit_while_reading(client)

      check(client:)

      expect(workflow.reload.closer_staging_next_check_at).to be_within(5.seconds).of(7.minutes.from_now)
    end

    # Finding: the window is about when the release went through, not when it was read.
    it "records a release finished within the window even when read after it" do
      workflow.update!(closer_staging_completed_at: 100.minutes.ago)
      finished = (100.minutes.ago + 89.minutes).utc.change(usec: 0)
      delivered(1, declared, finished)

      check

      expect(workflow.reload).to have_attributes(blocked_at: nil, closer_staging_deployed_at: finished)
    end

    it "stops the work when the release went through only past the window" do
      completed = 100.minutes.ago.utc.change(usec: 0)
      workflow.update!(closer_staging_completed_at: completed)
      delivered(1, declared, completed + 91.minutes)

      check

      expect(workflow.reload).to have_attributes(blocked_kind: "staging_deploy", closer_staging_deployed_at: nil,
                                                 closer_staging_last_error_code: "staging_deploy_late")
      stopped = Member::AutomationSummary.new(workflow:, attempts: [], decides: true, cto_name: "Alessio").stopped
      expect(stopped).to eq(I18n.t("member.tickets.automation.summary.stopped.staging_deploy.late"))
    end

    it "looks again when GitHub cannot be read, and stops only after a second failed read past the window" do
      client = instance_double(Github::Client)
      allow(client).to receive(:repository_workflow_runs).and_raise(Github::Client::Error.new("boom", code: "github_timeout"))
      workflow.update!(closer_staging_completed_at: 2.hours.ago)

      check(client:)
      expect(workflow.reload).to have_attributes(blocked_at: nil, closer_staging_last_error_code: "staging_deploy_unreadable")

      check(client:)
      expect(workflow.reload).to have_attributes(blocked_kind: "staging_deploy",
                                                 closer_staging_last_error_code: "staging_deploy_unreadable")
    end

    # R-3 — once staging held the work, GitHub unreadable never stops it, and no full check is stamped:
    # production waits until GitHub can be read again.
    it "never stops held work on an unreadable GitHub, and leaves production waiting for a full check" do
      night!
      delivered(1, declared, at("01:18"))
      check(now: at("01:20"))
      expect(workflow.reload.staging_history_checked_at).to eq(at("01:20"))

      down = instance_double(Github::Client)
      allow(down).to receive(:repository_workflow_runs).and_raise(Github::Client::Error.new("boom", code: "github_timeout"))
      check(now: at("03:00"), client: down)
      check(now: at("03:30"), client: down)

      expect(workflow.reload).to have_attributes(blocked_at: nil, closer_staging_deployed_at: at("01:18"),
                                                 staging_history_checked_at: at("01:20"),
                                                 closer_staging_last_error_code: "staging_deploy_unreadable")
      expect(reason(now: at("03:30"))).to eq(reason: Agents::Workflows::ProductionHold::STAGING_DEPLOY)

      check(now: at("03:33"))
      expect(reason(now: at("03:33"))).to be_nil
    end

    # A check that could not read every run GitHub lists is not a full one: it stamps nothing and stops nothing.
    it "does not stop the work on a check with runs left unread, past the window" do
      workflow.update!(closer_staging_completed_at: 2.hours.ago)

      check(client: github(complete: false))

      expect(workflow.reload).to have_attributes(blocked_at: nil, closer_staging_deployed_at: nil,
                                                 staging_history_checked_at: nil)
    end

    it "does not take a check with runs left unread as a full one" do
      finished = 10.minutes.ago.utc.change(usec: 0)
      delivered(1, declared, finished)
      check(now: finished + 3.hours)
      expect(workflow.reload.staging_history_checked_at).to be_present

      check(client: github(complete: false), now: finished + 3.hours + 3.minutes)

      expect(workflow.reload).to have_attributes(blocked_at: nil, closer_staging_deployed_at: finished,
                                                 staging_history_checked_at: nil)
      expect(reason(now: finished + 3.hours + 3.minutes)).to eq(reason: Agents::Workflows::ProductionHold::STAGING_DEPLOY)
    end

    # AC-2 / AC-3 — a proof without interruption: a later release that keeps the work does not reset the wait,
    # every check confirms it, and production opens once the wait is over and a full check came after it.
    it "keeps the whole wait through a release that keeps the work" do
      night!
      contains["e" * 40] = true
      delivered(1, declared, at("01:18"))
      check(now: at("01:20"))
      delivered(2, "e" * 40, at("02:10"))
      check(now: at("02:12"))

      expect(workflow.reload).to have_attributes(closer_staging_deployed_at: at("01:18"), blocked_at: nil)
      expect(reason(now: at("03:00"))).to eq(reason: "staging_soak", until: at("03:18"))
      expect(reason(now: at("03:19"))).to eq(reason: Agents::Workflows::ProductionHold::STAGING_DEPLOY)

      check(now: at("03:20"))
      expect(workflow.reload.closer_staging_deployed_at).to eq(at("01:18"))
      expect(reason(now: at("03:20"))).to be_nil
    end

    # AC-1 / AC-2 — a release without the work replaces it: the wait is cleared and production holds, with no
    # 90-minute stop; the next release that holds the work starts the wait again, without anyone unblocking.
    it "clears the wait when staging loses the work, and starts it again from the next release that holds it" do
      night!
      contains["c" * 40] = false
      contains["e" * 40] = true
      delivered(1, declared, at("01:18"))
      check(now: at("01:20"))
      delivered(2, "c" * 40, at("01:47"))
      check(now: at("01:50"))

      expect(workflow.reload).to have_attributes(closer_staging_deployed_at: nil, blocked_at: nil,
                                                 closer_staging_last_error_code: "staging_deploy_replaced")
      expect(reason(now: at("04:00"))).to eq(reason: Agents::Workflows::ProductionHold::STAGING_DEPLOY)

      check(now: at("02:40"))
      expect(workflow.reload).to have_attributes(blocked_at: nil, closer_staging_deployed_at: nil)

      delivered(3, "e" * 40, at("02:57"))
      check(now: at("03:00"))
      expect(workflow.reload).to have_attributes(closer_staging_deployed_at: at("02:57"), blocked_at: nil,
                                                 closer_staging_last_error_code: nil)
      expect(reason(now: at("04:00"))).to eq(reason: "staging_soak", until: at("04:57"))
    end

    # CYRA-1453 — a stable release of older code goes through staging and takes the work away: nobody publishes the trial
    # version again, so the wait would never start again by itself.
    describe "when an older release takes the work off staging" do
      let(:tags) { %w[v0.38.0 v0.39.0-beta.1 v0.40.0-beta.1 v0.40.0-beta.2] }
      let(:tag_commits) { { "v0.39.0-beta.1" => declared, "v0.40.0-beta.2" => "e" * 40 } }
      let(:client) do
        github.tap do |double|
          allow(double).to receive(:tags) { tags }
          allow(double).to receive(:tag_commit) { |_, _, tag| tag_commits[tag] }
          allow(double).to receive(:create_ref)
        end
      end

      before do
        allow(Rails).to receive(:cache).and_return(ActiveSupport::Cache::MemoryStore.new)
        night!
        contains["c" * 40] = false
        contains["e" * 40] = true
        delivered(1, declared, at("01:18"))
        delivered(2, "c" * 40, at("01:47"))
      end

      def look(now) = described_class.call(workflow: workflow.reload, client:, now:)

      it "publishes the newest trial version that holds the work again, once" do
        look(at("01:50"))
        look(at("01:53"))

        expect(client).to have_received(:create_ref)
          .once.with(repository.github_installation_id, repository.full_name, "refs/tags/v0.40.0-beta.3", "e" * 40)
        expect(workflow.reload).to have_attributes(closer_staging_deployed_at: nil, blocked_at: nil,
                                                   closer_staging_last_error_code: "staging_deploy_replaced")
      end

      it "skips a newer trial version without the work" do
        contains["e" * 40] = false
        look(at("01:50"))

        expect(client).to have_received(:create_ref).with(anything, anything, "refs/tags/v0.39.0-beta.2", declared)
      end

      it "publishes again after another replacement" do
        look(at("01:50"))
        delivered(3, "e" * 40, at("02:10"))
        delivered(4, "c" * 40, at("02:40"))
        look(at("02:43"))

        expect(client).to have_received(:create_ref).twice
      end

      it "publishes nothing below the last stable version" do
        tags << "v0.41.0"
        look(at("01:50"))

        expect(client).not_to have_received(:create_ref)
      end

      it "tries again at the next check when GitHub refuses, and never stops the work" do
        calls = 0
        allow(client).to receive(:create_ref) { (calls += 1) == 1 ? raise(Github::Client::Error.new("boom", code: "R502-GITHUB-001")) : {} }
        look(at("01:50"))
        look(at("01:53"))

        expect(calls).to eq(2)
        expect(workflow.reload.blocked_at).to be_nil
      end
    end

    # CYRA-1450 — with no wait there is no time on staging to prove: having held the work once is enough.
    it "keeps production open with no wait when a later release replaces the work" do
      project.update!(production_hold_hours: 0)
      night!
      contains["c" * 40] = false
      delivered(1, declared, at("01:18"))
      delivered(2, "c" * 40, at("01:20"))
      check(now: at("01:22"))

      expect(workflow.reload).to have_attributes(closer_staging_deployed_at: at("01:18"), blocked_at: nil,
                                                 closer_staging_last_error_code: nil)
      expect(reason(now: at("01:22"))).to be_nil
    end

    it "still starts the wait again for a run whose approval added hours, with no project wait" do
      project.update!(production_hold_hours: 0)
      night!
      workflow.update!(guarded_hold_hours: 2)
      contains["c" * 40] = false
      delivered(1, declared, at("01:18"))
      delivered(2, "c" * 40, at("01:20"))
      check(now: at("01:22"))

      expect(workflow.reload).to have_attributes(closer_staging_deployed_at: nil,
                                                 closer_staging_last_error_code: "staging_deploy_replaced")
    end

    # AC-4 — a first check already counted 01:18 and 02:57; the delivery of an old version finished at 01:47
    # arrives late. The next check rebuilds the history and starts the wait again from 02:57.
    it "takes into account at the next check an old delivery that arrived after a newer one" do
      night!
      contains["c" * 40] = false
      contains["e" * 40] = true
      delivered(1, declared, at("01:18"))
      delivered(3, "e" * 40, at("02:57"))
      check(now: at("03:00"))
      expect(workflow.reload.closer_staging_deployed_at).to eq(at("01:18"))

      delivered(2, "c" * 40, at("01:47"))
      check(now: at("03:03"))

      expect(workflow.reload).to have_attributes(closer_staging_deployed_at: at("02:57"), blocked_at: nil)
      expect(reason(now: at("03:30"))).to eq(reason: "staging_soak", until: at("04:57"))
    end

    # AC-5 — an old version replaced the work and its delivery never arrived: the check finds it by reading
    # GitHub, saves it like the webhook would, and production holds.
    it "recovers the missing smoke check even when the deploy webhook arrived" do
      night!
      contains["c" * 40] = false
      delivered(1, declared, at("01:18"))
      undelivered(2, "c" * 40, at("01:47"))
      Github::RecordCiJobRun.call(repository:, job: listed_jobs.fetch(2).first)

      check(now: at("03:30"))

      expect(workflow.reload.closer_staging_deployed_at).to be_nil
      expect(Github::CiJobRun.where(run_id: 2).count).to eq(2)
      expect(reason(now: at("03:30"))).to eq(reason: Agents::Workflows::ProductionHold::STAGING_DEPLOY)
    end

    it "invalidates a previous full check when GitHub becomes unreadable after the wait" do
      night!
      delivered(1, declared, at("01:18"))
      check(now: at("03:30"))
      expect(workflow.reload.staging_history_checked_at).to eq(at("03:30"))

      unavailable = github
      allow(unavailable).to receive(:repository_workflow_runs).and_raise(Github::Client::Error.new("offline", code: "R502-GITHUB-001"))
      check(now: at("03:40"), client: unavailable)

      expect(workflow.reload.staging_history_checked_at).to eq(at("03:30"))
      expect(reason(now: at("03:40"))).to eq(reason: Agents::Workflows::ProductionHold::STAGING_DEPLOY)
    end

    it "finds a replacement whose delivery never arrived by reading GitHub, and holds production" do
      night!
      contains["c" * 40] = false
      delivered(1, declared, at("01:18"))
      check(now: at("01:20"))
      expect(workflow.reload.closer_staging_deployed_at).to eq(at("01:18"))

      undelivered(2, "c" * 40, at("01:47"))
      check(now: at("03:30"))

      expect(workflow.reload).to have_attributes(closer_staging_deployed_at: nil, blocked_at: nil,
                                                 staging_history_checked_at: at("03:30"))
      expect(Github::CiJobRun.where(run_id: 2).count).to eq(2)
      expect(reason(now: at("03:30"))).to eq(reason: Agents::Workflows::ProductionHold::STAGING_DEPLOY)
    end

    # R-1 — the runs already saved by the webhook are not read again from GitHub.
    it "reads from GitHub only the runs whose jobs were never saved" do
      delivered(1, declared, 10.minutes.ago)
      listed << { "id" => 1, "run_attempt" => 1 }
      undelivered(2, declared, 5.minutes.ago)
      client = github

      check(client:)

      expect(client).to have_received(:workflow_run_jobs).once
      expect(client).to have_received(:workflow_run_jobs).with(repository.github_installation_id, repository.full_name,
                                                               2, filter: "all")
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

    # R-1 — work verified long ago, with no check armed: the watch reads its past release from GitHub.
    it "picks up work verified long ago and reads its trial release before calling it late" do
      completed = 1.day.ago.utc.change(usec: 0)
      workflow.update!(closer_staging_completed_at: completed, closer_staging_verified_at: completed,
                       closer_staging_next_check_at: nil)
      finished = completed + 12.minutes
      undelivered(1, declared, finished)
      allow(Github::Client).to receive(:new).and_return(github)

      expect(Agents::StagingProofJob.new.send(:deploy_watch_records)).to include(workflow)
      Agents::StagingProofJob.new.send(:watch_deploys)

      expect(workflow.reload).to have_attributes(blocked_at: nil, closer_staging_deployed_at: finished)
    end

    # WI-5 — a trial release step that ends checks at once the work waiting on that repository.
    it "checks at once the work waiting on the repository when a staging step ends" do
      workflow.update!(closer_staging_deployed_at: 1.hour.ago)
      other_project = create(:ticket, organization:, with_agent_workflow: true).agent_workflow
      other_project.update!(closer_staging_completed_at: 1.hour.ago, closer_staging_verified_at: 50.minutes.ago)
      payload = {
        "action" => "completed",
        "repository" => { "id" => repository.repo_id },
        "installation" => { "id" => repository.installation.installation_id },
        "workflow_job" => release_jobs(7, "c" * 40, 1.minute.ago).last
      }

      expect { Github::Webhooks::WorkflowJob.call(payload:) }
        .to have_enqueued_job(Agents::StagingWatchJob).with(workflow.id).exactly(:once)

      allow(Agents::Staging::WatchDeploy).to receive(:call)
      Agents::StagingWatchJob.perform_now(workflow.id)
      expect(Agents::Staging::WatchDeploy).to have_received(:call).with(workflow:)
    end

    it "does not check anything when another job of the repository ends" do
      payload = {
        "action" => "completed",
        "repository" => { "id" => repository.repo_id },
        "installation" => { "id" => repository.installation.installation_id },
        "workflow_job" => step(run_id: 7, attempt: 1, index: 3, name: "ci / rspec", sha: "c" * 40,
                               conclusion: "success", at: 1.minute.ago)
      }

      expect { Github::Webhooks::WorkflowJob.call(payload:) }.not_to have_enqueued_job(Agents::StagingWatchJob)
      expect(Github::CiJobRun.count).to eq(1)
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
