# frozen_string_literal: true

require "rails_helper"

# CYRA-1136 — an accepted autopilot delivery addresses the GitHub comments its attempt received, and a
# separate job resolves them on GitHub. A stopped attempt leaves them pending and open.
RSpec.describe Agents::Attempts::Deliver, "GitHub review comments" do
  let(:organization) { create(:organization) }
  let(:project) { create(:project, organization:) }
  let!(:repository) { create(:github_repository, project:) }
  let(:ticket) { create(:ticket, organization:, project:, with_agent_workflow: true) }
  let(:workflow) { ticket.agent_workflow }
  let(:account) { create(:account) }
  let!(:membership) { create(:membership, account:, organization:, role: :owner) }
  let!(:comment) do
    Agents::ReviewComment.create!(workflow:, thread_id: "T1", repository_full_name: repository.full_name,
                                  pull_number: 7, body: "Rename this", path: "app/a.rb", line: 3)
  end

  before do
    organization.update_column(:cto_id, account.id)
    workflow.update!(ticket_snapshot_digest: "snapshot", triage_started_at: 3.hours.ago, triaged_at: 3.hours.ago,
                     planned_at: 2.hours.ago, approved_at: 1.hour.ago, autopilot_started_at: 1.minute.ago)
  end

  def deliver(result, received: true)
    Agents::Lease.where(ticket:).delete_all
    profile = Agents::PhaseProfile.for("autopilot")
    sa = Accounts::Service::Create.call(organization:, name: "Host SA #{SecureRandom.hex(3)}", project_ids: [ project.id ]).value
    host = create(:agent_host, organization:, service_account: sa, last_heartbeat_at: Time.current,
                               repositories: [ project.key ], runtimes: [ { "name" => profile.runtime, "present" => true } ])
    run_id = "run-#{SecureRandom.hex(3)}"
    @attempt = create(:agent_attempt, organization:, workflow:, host:, service_account: sa, skill_key: profile.skill_key,
                                      external_run_id: run_id, phase: "autopilot", runtime: profile.runtime)
    create(:agent_lease, organization:, ticket:, host:, run_id:, execution_phase: "autopilot",
                         profile_digest: profile.digest, expires_at: 5.minutes.from_now)
    comment.update!(received_by_id: @attempt.id) if received
    reviewer = profile.runtime == "claude" ? "codex" : "claude"
    described_class.call(
      organization:, host:, attempt: @attempt,
      payload: { runtime: profile.runtime, reviewer_runtime: reviewer, result: result.merge(code: ticket.code),
                 review: review_for("autopilot", summary: "Clear and accurate report."), observed: observed_head }
    )
  end

  def delivered
    { state: "delivered", security_findings: [], gate: { passed: true }, review: { verdict: "approved" }, cycles: 1,
      delivery: { prUrl: "https://github.com/#{repository.full_name}/pull/7", cyiStatus: "in_review", autoMerged: false } }
  end

  it "leaves a thread pending when a different pull request was delivered" do
    congela_vincolo!(workflow)
    comment.update!(pull_number: 8)

    expect(deliver(delivered)).to be_ok
    expect(comment.reload.attempt_id).to be_nil
  end

  it "does not resolve a selection omitted from the claim" do
    congela_vincolo!(workflow)

    expect(deliver(delivered, received: false)).to be_ok
    expect(comment.reload.attempt_id).to be_nil
  end

  it "does not assume that a previous delivery addressed new feedback" do
    congela_vincolo!(workflow)

    previous = delivered.except(:review).merge(state: "already-delivered", gate: { passed: nil }, cycles: 0,
                                               reason: "The approved plan was delivered during an earlier session.")
    expect(deliver(previous)).to be_ok
    expect(comment.reload.attempt_id).to be_nil
  end

  it "keeps the selection open while waiting for verification" do
    congela_vincolo!(workflow)

    outcome = nil
    expect { outcome = deliver(delivered) }.not_to have_enqueued_job(Agents::ResolveReviewCommentsJob)
    expect(outcome).to be_ok, -> { outcome.error.inspect }
    expect(comment.reload.attempt_id).to eq(@attempt.id)
  end

  it "leaves the comments pending and open when the agent stops" do
    blocked = { contract_version: 2, state: "blocked", security_findings: [],
                failure: { category: "unknown", summary: "Two comments ask opposite things: which one?",
                           retryable: false, human_action: "Choose one." } }

    expect { deliver(blocked) }.not_to have_enqueued_job(Agents::ResolveReviewCommentsJob)
    expect(comment.reload.attempt_id).to be_nil
    expect(workflow.reload.blocked_reason).to include("which one?")
  end
end
