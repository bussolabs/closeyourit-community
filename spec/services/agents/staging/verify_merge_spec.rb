# frozen_string_literal: true

require "rails_helper"

# CYRA-620 — il lavoro andava avanti perché la macchina scriveva «fatto». Se l'ultimo passaggio non
# riusciva — spedizione rifiutata, connessione caduta, copia di lavoro vecchia — nessuno se ne
# accorgeva: il passo dopo partiva lo stesso, e in produzione poteva uscire un codice diverso da
# quello approvato, o nessuno.
RSpec.describe Agents::Staging::VerifyMerge do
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
                autopilot_approved_at: 2.hours.ago, closer_staging_started_at: 90.minutes.ago,
                closer_staging_completed_at: 1.minute.ago, ticket_snapshot_digest: "snapshot")
    end
  end
  let!(:candidate) do
    create(:agent_delivery_candidate, :verified_passing, workflow:, organization:, repository:,
                                      repository_full_name: "bussolabs/closeyourit-rails",
                                      head_sha: "a" * 40, base_ref: "main").tap do |riga|
      workflow.update!(review_candidate: riga)
    end
  end

  # Il commit che il closer DICHIARA di aver preparato: sta nel result del tentativo, che è audit
  # immutabile. Non si prende dal ramo, che si muove.
  def dichiara(commit = "b" * 40)
    create(:agent_attempt, workflow:, organization:, phase: "closer_staging", status: :approved,
                           result: { "code" => ticket.code, "state" => "staging-released",
                                     "tag" => "v1.0.0-beta.1", "commit" => commit })
  end

  def client_che_risponde(*esiti)
    coda = esiti.dup
    instance_double(Github::Client).tap do |c|
      allow(c).to receive(:commit_contained?) { coda.shift }
    end
  end

  it "interroga GitHub col numero dell'installazione, non con la chiave interna (CYRA-762)" do
    dichiara
    client = client_che_risponde(true, true)

    described_class.call(workflow:, client:)

    expect(client).to have_received(:commit_contained?)
      .with(repository.installation.installation_id, anything, anything, anything).at_least(:once)
  end

  it "vede il codice approvato atterrato: la prova è scritta e la produzione si apre" do
    dichiara

    described_class.call(workflow:, client: client_che_risponde(true, true))

    # CYRA-1366 — the next check left is the watch on the trial release, until production starts.
    expect(workflow.reload).to have_attributes(closer_staging_verified_at: be_present,
                                               closer_staging_next_check_at: be_within(5.seconds).of(3.minutes.from_now),
                                               closer_staging_last_error_code: nil)
    # CYRA-629 — la prova aperta apre la produzione davvero: non c'è più un pulsante in mezzo.
    expect(workflow.phase).to eq("closer_production_queued")
  end

  # CYRA-1278 — where the project asks for it, the verified merge stops before production for a person.
  it "stops before production when the project asks for a go-ahead" do
    project.update!(production_approval_required: true)
    dichiara

    described_class.call(workflow:, client: client_che_risponde(true, true))

    expect(workflow.reload).to have_attributes(closer_staging_verified_at: be_present,
                                               blocked_phase: "closer_production",
                                               blocked_kind: "production_approval")
  end

  # CYRA-1375 — In Review only when a person can accept the work for production.
  it "keeps the ticket out of review when production goes on without a person" do
    in_review = create(:ticket_status, :in_review, organization:)
    dichiara

    described_class.call(workflow:, client: client_che_risponde(true, true))

    expect(ticket.reload.status).not_to eq(in_review)
  end

  it "puts the ticket on the review status when production waits for a go-ahead" do
    project.update!(production_approval_required: true)
    in_review = create(:ticket_status, :in_review, organization:)
    dichiara

    described_class.call(workflow:, client: client_che_risponde(true, true))

    expect(ticket.reload.status).to eq(in_review)
  end

  it "still opens production when the organization has no review status" do
    dichiara

    described_class.call(workflow:, client: client_che_risponde(true, true))

    expect(workflow.reload.phase).to eq("closer_production_queued")
  end

  # CYRA-1193 — the merge as proof of done used to complete the work here, on a beta tag: the
  # ticket became done and the stable release never happened. The merge still opens production.
  it "with the merge as proof of done, the verified merge opens production and completes nothing" do
    create(:ticket_status, :done, organization:)
    congela_piano!(workflow, kind: "merge")
    dichiara

    described_class.call(workflow:, client: client_che_risponde(true, true))

    workflow.reload
    expect(workflow.completed_at).to be_nil
    expect(workflow.ready_execution_phase).to eq("closer_production")
    expect(ticket.reload.status&.category).not_to eq("done")
  end

  it "with a production proof, the verified merge opens production and completes nothing" do
    congela_piano!(workflow, kind: "deploy_smoke", environment_id: SecureRandom.uuid)
    dichiara

    described_class.call(workflow:, client: client_che_risponde(true, true))

    expect(workflow.reload.completed_at).to be_nil
    expect(workflow.phase).to eq("closer_production_queued")
  end

  # Le due domande non sono la stessa: una macchina che lavora su una copia vecchia può spingere
  # qualcosa che atterra benissimo e non è il codice che è stato approvato.
  it "il commit dichiarato è atterrato ma NON contiene il codice approvato: non passa" do
    dichiara

    described_class.call(workflow:, client: client_che_risponde(true, false))

    expect(workflow.reload.closer_staging_verified_at).to be_nil
    expect(workflow.phase).to eq("verifying_staging")
  end

  it "il commit dichiarato non è atterrato: aspetta e riprova, senza chiamare nessuno" do
    dichiara

    described_class.call(workflow:, client: client_che_risponde(false))

    expect(workflow.reload).to have_attributes(closer_staging_verified_at: nil, blocked_at: nil,
                                               closer_staging_next_check_at: be_present,
                                               closer_staging_last_error_code: "not_merged_yet")
  end

  # Oltre la finestra di grazia non è più «non ancora»: è «non è arrivato», e serve una persona.
  it "oltre la grazia smette di riprovare e chiama una persona" do
    dichiara
    workflow.update!(closer_staging_completed_at: 1.hour.ago)

    described_class.call(workflow:, client: client_che_risponde(false))

    expect(workflow.reload).to have_attributes(blocked_at: be_present, blocked_phase: "closer_staging",
                                               closer_staging_next_check_at: nil)
    expect(workflow.blocked_reason).to include("staging_proof", "staging_not_merged")
  end

  # «Non ho potuto guardare» non è «non è arrivato»: si aspetta, non si chiama nessuno.
  it "il servizio non risponde: riprova, e la lavorazione non risulta ferma" do
    dichiara
    client = instance_double(Github::Client)
    allow(client).to receive(:commit_contained?)
      .and_raise(Github::Client::Error.new("giù", code: "R502-GITHUB-001"))

    described_class.call(workflow:, client:)

    expect(workflow.reload).to have_attributes(blocked_at: nil, closer_staging_verified_at: nil,
                                               closer_staging_next_check_at: be_present,
                                               closer_staging_last_error_code: "R502-GITHUB-001")
  end

  it "una risposta definitiva chiama una persona invece di riprovare all'infinito" do
    dichiara
    client = instance_double(Github::Client)
    allow(client).to receive(:commit_contained?)
      .and_raise(Github::Client::Error.new("assente", code: "R404-GITHUB-001", status: :not_found))

    described_class.call(workflow:, client:)

    expect(workflow.reload.blocked_at).to be_present
    expect(workflow.closer_staging_next_check_at).to be_nil
  end

  # Senza il commit dichiarato non c'è niente da confrontare, e fingere che vada bene sarebbe il
  # guasto peggiore: si chiama una persona.
  it "senza il commit dichiarato chiama una persona, invece di passare" do
    described_class.call(workflow:, client: client_che_risponde(true, true))

    expect(workflow.reload.blocked_at).to be_present
    expect(workflow.blocked_reason).to include("staging_evidence_missing")
  end

  # Una prova già scritta non si riscrive: è la firma di ciò che il sistema ha visto.
  it "un secondo giro su una prova già scritta non la tocca" do
    dichiara
    described_class.call(workflow:, client: client_che_risponde(true, true))
    prima = workflow.reload.closer_staging_verified_at

    client = instance_double(Github::Client)
    allow(client).to receive(:commit_contained?).and_raise("non doveva guardare di nuovo")
    described_class.call(workflow: workflow.reload, client:)

    expect(workflow.reload.closer_staging_verified_at).to eq(prima)
  end

  # CYRA-1294 — where the project asks for it, the merge is not enough: the trial release must have gone through.
  describe "waiting for the trial release" do
    def job(name, conclusion) = { "name" => name, "conclusion" => conclusion }

    def client_with_run(conclusion, jobs)
      client_che_risponde(true, true).tap do |client|
        allow(client).to receive(:workflow_runs).and_return(conclusion ? [ { "head_sha" => "b" * 40, "id" => 1, "conclusion" => conclusion } ] : [])
        allow(client).to receive(:workflow_run_jobs).and_return(jobs)
      end
    end

    let(:green_jobs) { [ job("ci / deploy-staging", "success"), job("ci / smoke-staging", "success") ] }

    # A frozen proof is written once: each example picks its kind before the plan is frozen.
    let(:proof) { { kind: "deploy_smoke", environment_id: SecureRandom.uuid } }

    before do
      congela_piano!(workflow, **proof)
      dichiara
    end

    it "verifies on the merge alone while the rule is off" do
      client = client_with_run(nil, [])

      described_class.call(workflow:, client:)

      expect(workflow.reload.closer_staging_verified_at).to be_present
      expect(client).not_to have_received(:workflow_runs)
    end

    # CYRA-1366 — with the rule off the trial release is still watched until production starts.
    it "arms the watch on the trial release while the rule is off" do
      described_class.call(workflow:, client: client_with_run(nil, []))

      expect(workflow.reload.closer_staging_next_check_at).to be_within(5.seconds).of(3.minutes.from_now)
      expect(workflow.ready_execution_phase).to eq("closer_production")
    end

    # CYRA-1424 AC-2 — with a staging channel and the rule off, the merge and the tag do not start the wait.
    context "when the project has a staging channel and the rule is off" do
      before do
        staging = create(:environment, organization:, code: "staging")
        project.environments << staging
        repository.update!(staging_environment: staging)
      end

      it "verifies the merge, keeps watching and holds production until the trial release" do
        described_class.call(workflow:, client: client_with_run(nil, []))

        expect(workflow.reload).to have_attributes(closer_staging_verified_at: be_present,
                                                   closer_staging_deployed_at: nil,
                                                   closer_staging_next_check_at: be_present)
        expect(Agents::Workflows::ProductionHold.reason(workflow, now: 5.hours.from_now))
          .to eq(reason: Agents::Workflows::ProductionHold::STAGING_DEPLOY)
      end
    end

    context "when the project switched the rule on" do
      before { project.update!(staging_deploy_proof: "1") }

      it "verifies once the deploy and the smoke check succeeded" do
        described_class.call(workflow:, client: client_with_run("success", green_jobs))

        expect(workflow.reload.closer_staging_verified_at).to be_present
        expect(workflow.closer_staging_next_check_at).to be_nil
      end

      # CYRA-1424 — the time of the trial release is GitHub's, the end of its smoke check, not the check's own.
      it "records when the smoke check of the trial release finished" do
        jobs = [ job("ci / deploy-staging", "success").merge("completed_at" => "2026-12-14T16:40:02Z"),
                 job("ci / smoke-staging", "success").merge("completed_at" => "2026-12-14T16:43:17Z") ]

        described_class.call(workflow:, client: client_with_run("success", jobs))

        expect(workflow.reload.closer_staging_deployed_at).to eq(Time.zone.parse("2026-12-14T16:43:17Z"))
      end

      # CYRA-1424 — with a staging channel too: only GitHub's time counts, and only within the window.
      context "with a staging channel" do
        before do
          staging = create(:environment, organization:, code: "staging")
          project.environments << staging
          repository.update!(staging_environment: staging)
        end

        def released_jobs(finished)
          [ job("ci / deploy-staging", "success").merge("completed_at" => (finished - 1.minute).iso8601),
            job("ci / smoke-staging", "success").merge("completed_at" => finished.iso8601) ]
        end

        it "distinguishes an unreadable release from an absent one" do
          client = client_with_run(nil, [])
          allow(client).to receive(:commit_contained?).and_return(true)
          allow(client).to receive(:workflow_runs).and_raise(Github::Client::Error.new("timeout", code: "github_timeout"))
          workflow.update!(closer_staging_completed_at: 241.minutes.ago, closer_staging_last_error_code: "staging_run_pending")
          described_class.call(workflow:, client:)

          expect(workflow.reload).to have_attributes(blocked_at: nil, closer_staging_last_error_code: "staging_deploy_unreadable")
          described_class.call(workflow:, client:)
          expect(workflow.reload.blocked_reason).to include("staging_deploy_unreadable")
          expect(described_class.deploy_stop_key(workflow)).to eq("unreadable")
        end

        it "ignores a failure read concurrently with a stored success" do
          client = client_with_run("failure", [ job("deploy-staging", "failure") ])
          at = 10.seconds.ago.change(usec: 0)
          allow(client).to receive(:workflow_runs) do
            Agents::Workflow.find(workflow.id).update!(closer_staging_verified_at: at, closer_staging_deployed_at: at)
            [ { "head_sha" => "b" * 40, "id" => 1, "conclusion" => "failure" } ]
          end

          described_class.call(workflow:, client:)

          expect(workflow.reload).to have_attributes(blocked_at: nil, closer_staging_deployed_at: at)
        end

        it "asks again when GitHub does not say when the release finished, never taking the check's time" do
          described_class.call(workflow:, client: client_with_run("success", green_jobs))

          expect(workflow.reload).to have_attributes(closer_staging_verified_at: nil, closer_staging_deployed_at: nil,
                                                     blocked_at: nil,
                                                     closer_staging_last_error_code: "staging_deploy_untimed")
          expect(workflow.closer_staging_next_check_at).to be_within(5.seconds).of(3.minutes.from_now)
        end

        it "calls a person when the release is still without its time at the second answer past the window" do
          workflow.update!(closer_staging_completed_at: 5.hours.ago, closer_staging_last_error_code: "staging_run_pending")
          client = client_with_run("success", green_jobs)
          allow(client).to receive(:commit_contained?).and_return(true)

          described_class.call(workflow:, client:)
          expect(workflow.reload.blocked_at).to be_nil

          described_class.call(workflow:, client:)
          expect(workflow.reload).to have_attributes(closer_staging_verified_at: nil, blocked_kind: "staging_deploy",
                                                     closer_staging_deployed_at: nil)
          expect(workflow.blocked_reason).to include("staging_deploy_untimed")
        end

        it "verifies a release finished within the window even when read after it" do
          completed = 250.minutes.ago.utc.change(usec: 0)
          workflow.update!(closer_staging_completed_at: completed)

          described_class.call(workflow:, client: client_with_run("success", released_jobs(completed + 239.minutes)))

          expect(workflow.reload).to have_attributes(closer_staging_verified_at: be_present, blocked_at: nil,
                                                     closer_staging_deployed_at: completed + 239.minutes)
        end

        it "calls a person when the release went through only past the window" do
          completed = 250.minutes.ago.utc.change(usec: 0)
          workflow.update!(closer_staging_completed_at: completed)

          described_class.call(workflow:, client: client_with_run("success", released_jobs(completed + 241.minutes)))

          expect(workflow.reload).to have_attributes(closer_staging_verified_at: nil, closer_staging_deployed_at: nil,
                                                     blocked_kind: "staging_deploy")
          expect(workflow.blocked_reason).to include("staging_deploy_late")
          expect(described_class.deploy_stop_key(workflow)).to eq("late")

          Agents::Workflows::Unblock.call(workflow:, actor: nil, by_supporter: true)
          described_class.call(workflow:, client: client_with_run("success", released_jobs(completed + 241.minutes)))
          expect(workflow.reload).to have_attributes(blocked_at: nil, closer_staging_completed_at: completed,
                                                     closer_staging_deployed_at: completed + 241.minutes)
        end
      end

      # CYRA-1366 AC-1 — a cancelled trial release keeps production shut, and the card says why in words.
      it "stops before production on a cancelled trial release, with a readable reason" do
        cancelled = [ job("ci / deploy-staging", "cancelled"), job("ci / smoke-staging", "skipped") ]

        described_class.call(workflow:, client: client_with_run("cancelled", cancelled))

        expect(workflow.reload).to have_attributes(closer_staging_verified_at: nil, blocked_kind: "staging_deploy",
                                                   blocked_phase: "closer_staging")
        expect(workflow.ready_execution_phase).to be_nil
        stopped = I18n.with_locale(:it) do
          Member::AutomationSummary.new(workflow:, attempts: [], decides: true, pending_questions: 0,
                                        cto_name: "Alessio").stopped
        end
        expect(stopped).to include("rilascio di prova è fallito o è stato annullato")
        expect(stopped).not_to include("staging_run_failed")
      end

      # CYRA-1366 AC-2 — a tag sent again after a cancelled run: the run that went fine counts.
      it "opens production when a later run on the same commit went fine after a cancelled one" do
        client = client_che_risponde(true, true)
        allow(client).to receive(:workflow_runs)
          .and_return([ { "head_sha" => "b" * 40, "id" => 1, "conclusion" => "cancelled" }, { "head_sha" => "b" * 40, "id" => 2, "conclusion" => "success" } ])
        allow(client).to receive(:workflow_run_jobs).with(anything, anything, 1, filter: "all")
          .and_return([ job("ci / deploy-staging", "cancelled"), job("ci / smoke-staging", "skipped") ])
        allow(client).to receive(:workflow_run_jobs).with(anything, anything, 2, filter: "all").and_return(green_jobs)

        described_class.call(workflow:, client:)

        expect(workflow.reload).to have_attributes(closer_staging_verified_at: be_present, blocked_at: nil)
        expect(workflow.ready_execution_phase).to eq("closer_production")
      end

      it "waits while the trial release has not finished" do
        described_class.call(workflow:, client: client_with_run(nil, []))

        expect(workflow.reload).to have_attributes(closer_staging_verified_at: nil, blocked_at: nil,
                                                   closer_staging_last_error_code: "staging_run_pending")
        expect(workflow.closer_staging_next_check_at).to be_within(5.seconds).of(3.minutes.from_now)
      end

      it "calls a person when the trial release failed" do
        failed = [ job("ci / deploy-staging", "success"), job("ci / smoke-staging", "failure") ]

        described_class.call(workflow:, client: client_with_run("failure", failed))

        expect(workflow.reload.closer_staging_verified_at).to be_nil
        expect(workflow.blocked_reason).to include("staging_run_failed")
        expect(workflow.blocked_kind).to eq("staging_deploy")
      end

      it "calls a person when the trial release never shows up" do
        workflow.update!(closer_staging_completed_at: 241.minutes.ago)

        described_class.call(workflow:, client: client_with_run(nil, []))

        expect(workflow.reload.blocked_reason).to include("staging_not_deployed")
        expect(workflow.blocked_kind).to eq("staging_deploy")
      end

      # CYRA-1366 — every piece of work goes to production (CYRA-1193): a merge proof of done waits too.
      context "when the merge is the proof of done" do
        let(:proof) { { kind: "merge" } }

        it "waits for the trial release as well" do
          client = client_with_run(nil, [])

          described_class.call(workflow:, client:)

          expect(workflow.reload).to have_attributes(closer_staging_verified_at: nil,
                                                     closer_staging_last_error_code: "staging_run_pending")
          expect(client).to have_received(:workflow_runs)
        end
      end
    end
  end

  # CYRA-1379 — the trial-release step declared the approved code already shipped in a stable tag. The
  # server reads that tag on GitHub; the approved commit is the review candidate's head, never the declared one.
  describe "work already in production" do
    let!(:done) { create(:ticket_status, :done, organization:) }
    let(:in_progress) { create(:ticket_status, :in_progress, organization:) }
    let(:tag_sha) { "c" * 40 }

    before { ticket.update!(status: in_progress) }

    def declares_production(tag: "v1.4.0", commit: tag_sha, created_at: Time.current)
      create(:agent_attempt, workflow:, organization:, phase: "closer_staging", status: :approved, created_at:,
                             result: { "code" => ticket.code, "state" => "already-in-production",
                                       "tag" => tag, "commit" => commit })
    end

    def github(tag_commit: tag_sha, contained: true)
      instance_double(Github::Client).tap do |c|
        allow(c).to receive(:tag_commit).and_return(tag_commit)
        allow(c).to receive(:commit_contained?).and_return(contained)
      end
    end

    # AC-1
    it "closes the work as released when the stable tag contains the approved commit, calling nobody" do
      declares_production
      client = github

      described_class.call(workflow:, client:)

      expect(workflow.reload).to have_attributes(completed_at: be_present, closer_staging_verified_at: be_present,
                                                 blocked_at: nil, closer_staging_next_check_at: nil)
      expect(ticket.reload.status).to eq(done)
      expect(client).to have_received(:tag_commit)
        .with(repository.installation.installation_id, "bussolabs/closeyourit-rails", "v1.4.0")
      expect(client).to have_received(:commit_contained?)
        .with(repository.installation.installation_id, "bussolabs/closeyourit-rails", tag_sha, "a" * 40)
    end

    # AC-2
    it "stops the work with the reason when the tag does not contain the approved commit" do
      declares_production

      described_class.call(workflow:, client: github(contained: false))

      expect(workflow.reload).to have_attributes(completed_at: nil, blocked_phase: "closer_staging",
                                                 blocked_kind: "candidate_check")
      expect(workflow.blocked_reason).to include("already_in_production_not_contained", "v1.4.0")
      expect(ticket.reload.status).to eq(in_progress)
    end

    # AC-3
    it "stops the work with the reason when the declared tag does not exist" do
      declares_production(tag: "v9.9.9")

      described_class.call(workflow:, client: github(tag_commit: nil))

      expect(workflow.reload).to have_attributes(completed_at: nil, blocked_kind: "candidate_check")
      expect(workflow.blocked_reason).to include("already_in_production_tag_missing", "v9.9.9")
    end

    # AC-3 — the delivery contract refuses a prerelease tag; a row that carries one still closes nothing.
    it "stops the work with the reason on a prerelease tag, without asking GitHub" do
      declares_production(tag: "v1.4.0-beta.1")
      client = instance_double(Github::Client)

      described_class.call(workflow:, client:)

      expect(workflow.reload).to have_attributes(completed_at: nil, blocked_kind: "candidate_check")
      expect(workflow.blocked_reason).to include("already_in_production_not_stable")
    end

    it "stops when the declared commit is not the one the tag points at" do
      declares_production(commit: "d" * 40)

      described_class.call(workflow:, client: github)

      expect(workflow.reload.completed_at).to be_nil
      expect(workflow.blocked_reason).to include("already_in_production_commit_mismatch")
    end

    # Where the project proves its releases in production, a stable tag that never went live there is not enough.
    it "stops when the project proves its releases and this tag was never proved in production" do
      project.releases.create!(version: "v1.3.0", environment: "production", sha: "e" * 40, proved_at: 1.day.ago)
      declares_production

      described_class.call(workflow:, client: github)

      expect(workflow.reload.completed_at).to be_nil
      expect(workflow.blocked_reason).to include("already_in_production_not_proved")
    end

    it "closes when the tag is a release proved in production" do
      project.releases.create!(version: "v1.4.0", environment: "production", sha: tag_sha, proved_at: 1.hour.ago)
      declares_production

      described_class.call(workflow:, client: github)

      expect(workflow.reload.completed_at).to be_present
    end

    # «I could not look» is not «it is not there»: nothing is closed and nobody is called.
    it "retries without closing anything while GitHub does not answer" do
      declares_production
      client = instance_double(Github::Client)
      allow(client).to receive(:tag_commit).and_raise(Github::Client::Error.new("down", code: "R502-GITHUB-001"))

      described_class.call(workflow:, client:)

      expect(workflow.reload).to have_attributes(completed_at: nil, blocked_at: nil, closer_staging_verified_at: nil,
                                                 closer_staging_next_check_at: be_present,
                                                 closer_staging_last_error_code: "R502-GITHUB-001")
      expect(ticket.reload.status).to eq(in_progress)
    end

    it "keeps the work open and looks again while a prerequisite is still open" do
      blocker = create(:ticket, organization:, project:, status: in_progress)
      create(:ticket_dependency, ticket:, blocker:)
      declares_production

      described_class.call(workflow:, client: github)

      expect(workflow.reload).to have_attributes(completed_at: nil, closer_staging_verified_at: nil, blocked_at: nil,
                                                 closer_staging_last_error_code: "dependency_blocked",
                                                 closer_staging_next_check_at: be_present)
      expect(ticket.reload.status).to eq(in_progress)
    end

    # A later normal trial release (after a person unblocked the work) is the one that counts.
    it "follows the latest delivery when a normal trial release came after" do
      declares_production(created_at: 1.hour.ago)
      dichiara

      described_class.call(workflow:, client: client_che_risponde(true, true))

      expect(workflow.reload).to have_attributes(completed_at: nil, closer_staging_verified_at: be_present)
    end
  end
end
