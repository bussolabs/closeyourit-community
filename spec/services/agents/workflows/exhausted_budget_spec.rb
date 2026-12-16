# frozen_string_literal: true

require "rails_helper"

RSpec.describe Agents::Workflows::ExhaustedBudget do
  let(:organization) { create(:organization) }
  let(:project) { create(:project, organization:) }
  let(:ticket) { create(:ticket, organization:, project:, with_agent_workflow: true) }
  let(:workflow) { ticket.agent_workflow }

  def stop!(kind: "attempt_limit", phase: "autopilot")
    workflow.update!(blocked_at: Time.current, blocked_phase: phase, blocked_kind: kind,
                     blocked_reason: "#{kind}: #{phase} failed twice")
  end

  def attempt_on(engine)
    create(:agent_attempt, organization:, workflow:, phase: "autopilot", status: :review_failed, runtime: engine)
  end

  describe "cause codes in ticket history" do
    {
      "autopilot machine faults 3 times" => "machine_faults",
      "autopilot failed 1 times" => "judged_failures",
      "planner failed 3 times" => "unknown",
      "autopilot failed 0 times" => "unknown",
      "autopilot failed 2 times with private details" => "unknown"
    }.each do |reason, code|
      it "records #{code} for #{reason} without copying the reason" do
        stop!
        workflow.update!(budget_restart_engine: "codex", blocked_reason: "attempt_limit: #{reason}")

        described_class.call(workflow:)

        expect(ticket.events.find_by!(action: "workflow_set_aside").data)
          .to eq("phase" => "autopilot", "cause" => code)
      end
    end

    it "keeps the original cause across the engine switch" do
      attempt_on("claude")
      stop!(kind: "agent_blocked")

      described_class.call(workflow:)

      expect(ticket.events.find_by!(action: "workflow_restarted_other_engine").data)
        .to include("phase" => "autopilot", "cause" => "agent_blocked", "engine" => "codex")
    end

    it "records the stop created when the plan has no revisions left" do
      workflow.update!(budget_restart_engine: "codex")

      described_class.call(workflow:)

      expect(ticket.events.find_by!(action: "workflow_set_aside").data)
        .to eq("phase" => "planner", "cause" => "revisions_exhausted")
    end
  end

  # AC-1, AC-4 — the attempts ran out for the first time: the work starts over on the other engine and
  # nothing is asked of a person.
  describe "the first time the attempts run out" do
    it "restarts the work from scratch on the other engine" do
      attempt_on("claude")
      stop!

      expect(described_class.call(workflow:)).to be_ok
      fresh = ticket.reload.agent_workflow
      expect(fresh.id).not_to eq(workflow.id)
      expect(fresh).to have_attributes(budget_restart_engine: "codex", triage_requested_at: be_present,
                                       blocked_at: nil, cancelled_at: nil)
    end

    # CYRA-1357 — an agent's own stop is settled the same way.
    it "restarts a stop the agent declared itself" do
      attempt_on("claude")
      stop!(kind: "agent_blocked")

      expect(described_class.call(workflow:).value).to eq(:restarted)
      expect(ticket.reload.agent_workflow.budget_restart_engine).to eq("codex")
    end

    it "hands the work to claude when codex is the engine that failed" do
      attempt_on("codex")
      stop!

      described_class.call(workflow:)

      expect(ticket.reload.agent_workflow.budget_restart_engine).to eq("claude")
    end

    it "keeps the ticket out of nobody's queue: no stop is left behind" do
      attempt_on("claude")
      stop!

      described_class.call(workflow:)

      expect(Agents::Workflow.where(id: workflow.id)).to be_empty
      expect(ticket.reload.agent_eligibility).not_to eq("blocked")
    end

    it "writes the restart in the ticket history, with the engine it was handed to" do
      attempt_on("claude")
      stop!

      described_class.call(workflow:)

      event = ticket.events.find_by(action: "workflow_restarted_other_engine")
      expect(event).to be_present
      expect(event.data["engine"]).to eq("codex")
    end

    # The lease outlives the run it was taken for (it belongs to the ticket): left behind, the new run
    # would find the ticket held by a machine that is no longer working on it.
    it "lets the ticket go: the machine's lease is released" do
      attempt = attempt_on("claude")
      create(:agent_lease, organization:, ticket:, host: attempt.host,
                           run_id: attempt.external_run_id, expires_at: 5.minutes.from_now)
      stop!

      described_class.call(workflow:)

      expect(ticket.reload.agent_lease).to be_nil
    end
  end

  # CYRA-1382 — it ran out again: the work is set aside, which now means stopped and NOT closed. The run
  # waits in the approvals queue with the reason of its last try, and the ticket stays allowed.
  describe "the second time the attempts run out" do
    let(:account) { create(:account) }

    before do
      workflow.update!(budget_restart_engine: "codex")
      ticket.update!(agent_eligibility: :allowed, agent_eligibility_source: :automatic)
    end

    def queue_row
      create(:membership, account:, organization:, role: :owner)
      organization.update_column(:cto_id, account.id)
      projects = Projects::Project.where(id: project.id)
      Home::Approvals::Queue.call(account:, organization:, visible_projects: projects,
                                  visible_tickets: Ticketing::Ticket.where(project_id: project.id))
                            .items.find { |item| item.key == "agent_plan:#{workflow.id}" }
    end

    it "tracks the proposal through a hold and a restart without cancelling the workflow" do
      attempt = attempt_on("codex")
      repository = create(:github_repository, project:)
      candidate = create(:agent_delivery_candidate, workflow:, attempt:, repository:, repository_full_name: repository.full_name)
      operation = Agents::PullRequestOperation.record!(candidate)
      stop!

      expect(described_class.call(workflow:).value).to eq(:set_aside)
      expect(workflow.reload.cancelled_at).to be_nil
      expect(operation.reload).to have_attributes(desired_state: "closed", pending: true)
      workflow.update!(**Agents::Workflow.cleared_block)
      expect(operation.reload).to have_attributes(desired_state: "open", pending: true)
    end

    it "keeps the run open and stopped, marked as set aside" do
      attempt_on("codex")
      stop!

      expect(described_class.call(workflow:).value).to eq(:set_aside)
      expect(workflow.reload).to have_attributes(cancelled_at: nil, set_aside_at: be_present, blocked_at: be_present)
      expect(described_class.set_aside?(workflow)).to be(true)
      expect(described_class.held?(workflow)).to be(true)
    end

    # CYRA-1403 — the machines' version at the set-aside: a newer one may carry the fix the run waited for.
    it "records the newest automator version the organization's machines run" do
      create(:agent_host, organization:, automator_version: "1.2.0")
      create(:agent_host, organization:, automator_version: "1.10.0")
      create(:agent_host, :revoked, organization:, automator_version: "9.0.0")
      create(:agent_host, automator_version: "5.0.0")
      attempt_on("codex")
      stop!

      described_class.call(workflow:)

      expect(workflow.reload.set_aside_automator_version).to eq("1.10.0")
    end

    # AC-1 — the true reason of the last try is the one the stop already had.
    it "keeps the stop it had, with its reason" do
      attempt_on("codex")
      stop!

      described_class.call(workflow:)

      expect(workflow.reload).to have_attributes(blocked_kind: "attempt_limit", blocked_phase: "autopilot",
                                                 blocked_reason: "attempt_limit: autopilot failed twice")
    end

    # AC-1 — the run is in the approvals queue, with the reason of its last try, and the ticket stays allowed.
    it "shows the run in the approvals queue with its reason, and leaves the ticket allowed" do
      attempt_on("codex")
      stop!

      described_class.call(workflow:)

      row = queue_row
      expect(row).to be_present
      expect(row.stop_reason).to have_attributes(kind: "attempt_limit", phase: "autopilot")
      expect(row.stop_reason.reason).to be_present
      expect(ticket.reload.agent_eligibility).to eq("allowed")
    end

    it "does not touch the ticket's eligibility at all" do
      attempt_on("codex")
      stop!

      expect { described_class.call(workflow:) }
        .not_to(change { ticket.reload.attributes.slice("agent_eligibility", "agent_eligibility_reason", "agent_eligibility_decided_at") })
      expect(ticket.events.where(action: "agent_eligibility_overridden")).to be_empty
    end

    it "writes the set-aside in the ticket history" do
      attempt_on("codex")
      stop!

      described_class.call(workflow:)

      expect(ticket.events.where(action: "workflow_set_aside").count).to eq(1)
    end

    # R-2 — a late second settlement on the same stopped run changes nothing: one note, one line.
    it "sets the work aside once: a second settlement finds it already marked" do
      attempt_on("codex")
      stop!
      described_class.call(workflow:)

      expect(described_class.call(workflow:).value).to be_nil
      expect(ticket.events.where(action: "workflow_set_aside").count).to eq(1)
      expect(ticket.reload.comments.count).to eq(1)
    end

    # AC-3 — a plan whose revisions ran out twice was never stopped: the set-aside stops it, with a reason
    # that speaks of the revisions, and the queue shows it.
    it "stops a plan whose revisions ran out, with a reason about the revisions" do
      create(:agent_attempt, organization:, workflow:, phase: "planner", status: :approved, runtime: "codex")
      workflow.update!(triaged_at: 2.minutes.ago, planned_at: 1.minute.ago)

      expect(described_class.call(workflow:).value).to eq(:set_aside)
      expect(workflow.reload).to have_attributes(blocked_kind: "revisions_exhausted", blocked_phase: "planner",
                                                 cancelled_at: nil, set_aside_at: be_present)

      row = queue_row
      expect(row.stop_reason.kind).to eq("revisions_exhausted")
      expect(row.stop_reason.reason).to eq(I18n.t("agents.stop_reason.revisions_exhausted"))
    end

    it "leaves a note on the ticket, written by the machine that worked it" do
      attempt = attempt_on("codex")
      stop!

      described_class.call(workflow:)

      comment = ticket.reload.comments.last
      expect(comment.author).to eq(attempt.service_account)
      expect(comment).to be_kind_service
    end

    it "does not start a second run" do
      attempt_on("codex")
      stop!

      described_class.call(workflow:)

      expect(ticket.reload.agent_workflow).to eq(workflow)
    end
  end

  describe ".set_aside?" do
    let(:person) { create(:account) }

    it "is false for a run a person cancelled, even with the same words" do
      workflow.update!(cancelled_at: Time.current, cancelled_by: person,
                       cancellation_reason: "#{described_class::REASON_MARK} copied by hand")

      expect(described_class.set_aside?(workflow)).to be(false)
    end

    it "is false for a run that is neither closed nor marked, or no run at all" do
      expect(described_class.set_aside?(workflow)).to be(false)
      expect(described_class.set_aside?(nil)).to be(false)
    end

    # The runs set aside before CYRA-1382 were closed by the server: they are still recognised.
    it "is true for a run the server closed with the fixed mark" do
      workflow.update!(cancelled_at: Time.current, cancellation_reason: "#{described_class::REASON_MARK} autopilot ran out")

      expect(described_class.set_aside?(workflow)).to be(true)
      expect(described_class.closed?(workflow)).to be(true)
      expect(described_class.held?(workflow)).to be(false)
    end

    # A person who lets the work go on lifts the stop, and the mark goes with it.
    it "is false once the stop is lifted" do
      stop!
      workflow.update!(set_aside_at: Time.current)
      expect(described_class.set_aside?(workflow)).to be(true)

      workflow.update!(**Agents::Workflow.cleared_block)

      expect(workflow.reload.set_aside_at).to be_nil
      expect(described_class.set_aside?(workflow)).to be(false)
    end
  end

  # AC-3, AC-7 — the stops a person owns are decisions, not an exhausted budget.
  describe "stops only a person lifts" do
    %w[safety_stop held_by_person production_approval].each do |kind|
      it "leaves a #{kind} exactly where it is" do
        attempt_on("claude")
        stop!(kind:)

        expect(described_class.call(workflow:).value).to be_nil
        expect(ticket.reload.agent_workflow).to eq(workflow)
        expect(workflow.reload).to have_attributes(blocked_kind: kind, cancelled_at: nil)
      end
    end
  end

  # The length is part of the contract, as for the clarification line: the note is written outside the
  # delivery, so a line over the cap would not break a hand-over — it would just leave the ticket set
  # aside with no note, silently.
  it "keeps the note inside what a comment may hold, in every language" do
    I18n.available_locales.each do |locale|
      line = I18n.t("agents.exhausted_budget.service_line", locale:)
      expect(line.length).to be <= Ticketing::Constants::COMMENT_MAX_CHARS
    end
  end

  # CYRA-1382 — the note says where the work waits: stopped among the requests, for the team to decide.
  it "tells the reader the work waits among the requests for the team" do
    italian = I18n.t("agents.exhausted_budget.service_line", locale: :it)
    english = I18n.t("agents.exhausted_budget.service_line", locale: :en)
    expect(italian).to include("ferma tra le richieste", "decisione del team")
    expect(italian).not_to include("non devi fare niente")
    expect(english).to include("stopped among the requests", "team to decide")
    expect(english).not_to include("nothing to do")
  end

  # ── The state the settlement was decided on ───────────────────────────────────────────────────
  #
  # Between the decision and this call a person can press "retry" on that stop, approve the plan the
  # supporter could not, or cancel the run. Without the pin, the work that had just gone back to a
  # machine would be destroyed under its feet.
  describe "a run that moved since the decision" do
    it "leaves alone a stop a person has already lifted" do
      attempt_on("claude")
      stop!
      digest = described_class.state_digest(workflow)
      workflow.update!(**Agents::Workflow.cleared_block)

      expect(described_class.call(workflow:, digest:).value).to be_nil
      expect(ticket.reload.agent_workflow).to eq(workflow)
    end

    it "leaves alone a plan a person has approved meanwhile" do
      attempt_on("claude")
      workflow.update!(triaged_at: 2.minutes.ago, planned_at: 1.minute.ago)
      digest = described_class.state_digest(workflow)
      workflow.update!(approved_at: Time.current)

      expect(described_class.call(workflow:, digest:).value).to be_nil
      expect(ticket.reload.agent_workflow).to eq(workflow)
    end

    it "settles what has not moved" do
      attempt_on("claude")
      stop!

      expect(described_class.call(workflow:, digest: described_class.state_digest(workflow)).value)
        .to eq(:restarted)
    end
  end

  # Half a set-aside — a marked run with no note — would stay that way: the mark stops the next try.
  it "writes the whole set-aside or nothing at all" do
    workflow.update!(budget_restart_engine: "codex")
    attempt_on("codex")
    stop!
    allow(Ticketing::RecordActivity).to receive(:call).and_raise(ActiveRecord::StatementInvalid, "boom")

    expect { described_class.call(workflow:) }.to raise_error(ActiveRecord::StatementInvalid)
    expect(workflow.reload).to have_attributes(set_aside_at: nil, cancelled_at: nil)
  end

  # Those attempts ran out on a RELEASE: the code is written, a person said yes, and the run holds a
  # release number that must outlive even a cancel (CYRA-1031). Starting over would throw the approval
  # away; setting it aside would send back a ticket whose code is already on the main line. Both are
  # left to a person, as before — and the release number's foreign key would refuse the destroy anyway.
  it "leaves an approved delivery to a person, release number and all" do
    repository = create(:github_repository, project:)
    workflow.update!(triaged_at: 5.hours.ago, planned_at: 4.hours.ago, approved_at: 3.hours.ago,
                     autopilot_started_at: 2.hours.ago, autopilot_completed_at: 1.hour.ago,
                     autopilot_approved_at: 30.minutes.ago, closer_staging_started_at: 20.minutes.ago)
    Agents::ReleaseAssignment.create!(workflow:, github_repository: repository,
                                      execution_phase: "closer_staging", version: "v1.2.3-beta.1")
    create(:agent_attempt, organization:, workflow:, phase: "closer_staging", status: :failed, runtime: "claude")
    stop!(phase: "closer_staging")

    expect(described_class.call(workflow:).value).to be_nil
    expect(ticket.reload.agent_workflow).to eq(workflow)
    expect(workflow.reload).to have_attributes(blocked_kind: "attempt_limit", cancelled_at: nil)
  end

  it "does nothing on a run that is already over" do
    workflow.update!(completed_at: Time.current)

    expect(described_class.call(workflow:).value).to be_nil
    expect(ticket.reload.agent_workflow).to eq(workflow)
  end
end
