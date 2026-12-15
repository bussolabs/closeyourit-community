# frozen_string_literal: true

require "rails_helper"

# CYRA-1184 — the approvals queue from the terminal (`cyi approvals`): same queue, same card, same
# decisions as the web page, through the same services.
RSpec.describe "Cli::V1::Approvals", type: :request do
  let(:organization) { create(:organization) }
  let(:owner) { create(:account) }
  let(:project) { create(:project, organization:) }
  let(:headers) { { "Authorization" => "Bearer #{token_for(owner)}" } }

  before do
    create(:membership, account: owner, organization:, role: :owner)
    organization.update_column(:cto_id, owner.id)
  end

  def token_for(account)
    Accounts::ApiTokens::Issue.call(account:, organization:, name: "CLI").value[:secret]
  end

  def planned_workflow(title: "Plan to approve")
    ticket = create(:ticket, organization:, project:, title:)
    workflow = create(:agent_workflow, ticket:, triage_requested_at: 1.hour.ago, triaged_at: 30.minutes.ago,
                                       planned_at: Time.current, ticket_snapshot_digest: "snapshot")
    attempt = create(:agent_attempt, workflow:, organization:)
    Agents::Plan.create!(workflow:, attempt:, technical_analysis: "Touch the billing job", scenarios: [],
                         definition_of_done: [], notes: [], ticket_snapshot_digest: "snapshot")
    workflow
  end

  # Stopped for good: the attempts budget ran out on the planner, and the reason is written.
  def blocked_workflow(kind: "attempt_limit", reason: "attempt_limit: planner failed 2 times")
    ticket = create(:ticket, organization:, project:, title: "Stuck work")
    workflow = create(:agent_workflow, ticket:, triage_requested_at: 2.days.ago, triage_started_at: 1.day.ago,
                                       triaged_at: 20.hours.ago)
    create(:agent_attempt, workflow:, organization:, phase: "planner", status: :review_failed)
    workflow.update!(blocked_at: Time.current, blocked_phase: "planner", blocked_kind: kind, blocked_reason: reason)
    workflow
  end

  # CYRA-267 — rejected under the attempts cap: the phase stays claimed, the queue stops proposing it
  # and no blocked_at is written. Stopped all the same.
  def stalled_workflow
    ticket = create(:ticket, organization:, project:, title: "Stalled work")
    workflow = create(:agent_workflow, ticket:, triage_requested_at: 2.days.ago, triage_started_at: 1.day.ago)
    create(:agent_attempt, workflow:, organization:, phase: "triage", status: :review_failed)
    workflow
  end

  def review_ticket
    create(:ticket, organization:, project:, reviewer: owner, title: "Check the delivery",
                    status: create(:ticket_status, :in_review, organization:))
  end

  def data = response.parsed_body["data"]

  it "refuses a call without a bearer token" do
    get "/cli/v1/approvals"

    expect(response).to have_http_status(:unauthorized)
  end

  describe "GET index" do
    it "lists the queue with key, state, code and counts" do
      workflow = planned_workflow
      ticket = review_ticket

      get "/cli/v1/approvals", headers: headers

      expect(response).to have_http_status(:ok)
      keys = data.map { |row| row["key"] }
      expect(keys).to contain_exactly("agent_plan:#{workflow.id}", "review:#{ticket.id}")
      row = data.find { |r| r["key"] == "agent_plan:#{workflow.id}" }
      expect(row).to include("kind" => "agent_plan", "state" => "awaiting_approval", "code" => workflow.ticket.code,
                             "subtitle" => "Plan to approve", "deferred_until" => nil)
      expect(row["project"]).to eq("key" => project.key, "name" => project.name)
      expect(response.parsed_body["meta"]).to include("total" => 2)
      expect(response.parsed_body["meta"]["totals"]).to include("awaiting_approval" => 1, "review" => 1)
    end

    # CYRA-1329 / AC-2, AC-4 — on 2026-11-19 the queue held 74 stopped rows with nothing to show:
    # whoever had to decide could not tell what to do without opening the database.
    it "gives every stopped row the kind and the reason of its stop" do
      blocked = blocked_workflow
      stalled = stalled_workflow
      planned = planned_workflow

      get "/cli/v1/approvals", params: { state: "review_blocked" }, headers: headers

      stopped = data.select { |row| row["state"] == "review_blocked" }
      expect(stopped.map { |row| row["key"] })
        .to contain_exactly("agent_plan:#{blocked.id}", "agent_plan:#{stalled.id}")
      expect(stopped).to all(satisfy { |row| row["stop_reason"]["reason"].present? })
      expect(stopped.find { |row| row["key"] == "agent_plan:#{blocked.id}" }["stop_reason"])
        .to include("kind" => "attempt_limit", "phase" => "planner")
      # AC-6 — stopped under the cap: no block is written, so the kind is its own.
      expect(stopped.find { |row| row["key"] == "agent_plan:#{stalled.id}" }["stop_reason"])
        .to include("kind" => "stalled_review", "phase" => "triage")

      get "/cli/v1/approvals", headers: headers
      planned_row = data.find { |row| row["key"] == "agent_plan:#{planned.id}" }
      expect(planned_row["stop_reason"]).to be_nil
    end

    # CYRA-1332 — on 2026-11-20 the supporter handed 66 plans to a person and nothing said why.
    it "gives a plan the supporter handed to a person the reasons of the hand-over" do
      handed = planned_workflow
      plan = handed.plans.first
      Agents::SupporterDecision.create!(
        organization:, workflow: handed, target_type: "plan", target_id: plan.id, target_digest: "sha256:one",
        outcome: "escalated", engine: "codex", risk_score: 9,
        evidence: { "reasons" => %w[risk_above_threshold reserved_topic] }
      )
      unjudged = planned_workflow(title: "Not judged yet")

      get "/cli/v1/approvals", headers: headers

      note = data.find { |row| row["key"] == "agent_plan:#{handed.id}" }["stop_reason"]
      expect(note).to include("kind" => "plan_handed_over", "phase" => "planner")
      expect(note["reason"]).to include("risk 9").and include("risk is above").and include("reserved")
      expect(data.find { |row| row["key"] == "agent_plan:#{unjudged.id}" }["stop_reason"]).to be_nil
    end

    it "ignores a hand-over written on an older version of the plan" do
      workflow = planned_workflow
      old = workflow.plans.first
      Agents::SupporterDecision.create!(
        organization:, workflow:, target_type: "plan", target_id: old.id, target_digest: "sha256:old",
        outcome: "escalated", engine: "codex", risk_score: 9, evidence: { "reasons" => %w[low_confidence] }
      )
      Agents::Plan.create!(workflow:, attempt: old.attempt, version: 2, technical_analysis: "Second take",
                           scenarios: [], definition_of_done: [], notes: [], ticket_snapshot_digest: "snapshot")

      get "/cli/v1/approvals", headers: headers

      expect(data.find { |row| row["key"] == "agent_plan:#{workflow.id}" }["stop_reason"]).to be_nil
    end

    it "filters by state" do
      planned_workflow
      ticket = review_ticket

      get "/cli/v1/approvals", params: { state: "review" }, headers: headers

      expect(data.map { |row| row["key"] }).to eq([ "review:#{ticket.id}" ])
    end

    it "marks the rows deferred to tomorrow" do
      workflow = planned_workflow
      Home::Deferrals::Defer.call(account: owner, organization:, card_key: "agent_plan:#{workflow.id}")

      get "/cli/v1/approvals", headers: headers

      expect(data.first["deferred_until"]).to be_present
    end
  end

  describe "GET show" do
    it "returns the card with the plan in markdown and the decisions allowed" do
      workflow = planned_workflow

      get "/cli/v1/approvals/agent_plan/#{workflow.id}", headers: headers

      expect(response).to have_http_status(:ok)
      expect(data).to include("key" => "agent_plan:#{workflow.id}", "phase" => "awaiting_approval")
      expect(data["decisions"]).to include("approve", "reject", "ask")
      expect(data["plan"]).to include("version" => 1)
      expect(data["plan"]["markdown"]).to include("Touch the billing job")
      expect(data["ticket"]).to include("code" => workflow.ticket.code, "title" => "Plan to approve")
    end

    # CYRA-1329 / AC-1 — the kind and the reason of the stop, so nobody has to open the database.
    it "returns the kind and the reason of a stopped piece of work" do
      workflow = blocked_workflow

      get "/cli/v1/approvals/agent_plan/#{workflow.id}", headers: headers

      expect(data).to include("phase" => "review_blocked")
      expect(data["stop_reason"]).to include("kind" => "attempt_limit", "phase" => "planner")
      expect(data["stop_reason"]["reason"]).to include("Planning").and include("attempts")
    end

    # AC-6 — the same card for work stopped under the attempts cap, which has no block written.
    it "returns the reason of a piece of work stopped under the attempts cap" do
      workflow = stalled_workflow

      get "/cli/v1/approvals/agent_plan/#{workflow.id}", headers: headers

      expect(data["stop_reason"]).to include("kind" => "stalled_review", "phase" => "triage")
      expect(data["stop_reason"]["reason"]).to be_present
    end

    # CYRA-1332 — the same reasons on the card of a plan the supporter handed to a person.
    it "returns the reasons of a plan the supporter handed to a person" do
      workflow = planned_workflow
      Agents::SupporterDecision.create!(
        organization:, workflow:, target_type: "plan", target_id: workflow.plans.first.id,
        target_digest: "sha256:one", outcome: "escalated", engine: "codex", risk_score: 4,
        evidence: { "reasons" => %w[supporter_escalated low_confidence] }
      )

      get "/cli/v1/approvals/agent_plan/#{workflow.id}", headers: headers

      expect(data["stop_reason"]).to include("kind" => "plan_handed_over", "phase" => "planner")
      expect(data["stop_reason"]["reason"]).to include("risk 4").and include("not sure enough")
    end

    it "leaves the stop out of a card that is not stopped" do
      workflow = planned_workflow

      get "/cli/v1/approvals/agent_plan/#{workflow.id}", headers: headers

      expect(data["stop_reason"]).to be_nil
    end

    it "returns the agent questions with their proposed answers" do
      ticket = create(:ticket, organization:, project:, reviewer: owner)
      workflow = create(:agent_workflow, ticket:)
      clarification = create(:agent_clarification, workflow:, questions: [
        { "body" => "Which queue should it use?", "options" => [ { "label" => "default", "recommended" => true } ] }
      ])

      get "/cli/v1/approvals/clarification/#{clarification.id}", headers: headers

      expect(data["decisions"]).to eq([ "reply" ])
      question = data["questions"].first
      expect(question).to include("position" => 1, "body" => "Which queue should it use?")
      expect(question["options"].first).to include("label" => "default", "recommended" => true)
    end

    it "answers 404 for a card of another organization" do
      other = create(:organization)
      foreign = create(:ticket, organization: other, project: create(:project, organization: other))

      get "/cli/v1/approvals/review/#{foreign.id}", headers: headers

      expect(response).to have_http_status(:not_found)
    end
  end

  describe "POST decision" do
    it "only restarts the verified delivery shown to the reviewer" do
      status = create(:ticket_status, :in_progress, organization:)
      ticket = create(:ticket, organization:, project:, status:)
      now = Time.current
      workflow = create(:agent_workflow, ticket:, triage_requested_at: now, triaged_at: now, planned_at: now,
                                         approved_at: now, autopilot_started_at: now, autopilot_completed_at: now,
                                         candidate_verified_at: now)
      path = "/cli/v1/approvals/agent_plan/#{workflow.id}"
      params = { decision: "reject", text: "Redo", reject_mode: "rework" }
      get path, headers: headers
      key = data.fetch("delivery_key")

      post "#{path}/decision", params: params, headers: headers
      expect(workflow.reload.ready_execution_phase).to be_nil

      workflow.update!(candidate_verified_at: 1.minute.from_now)
      post "#{path}/decision", params: params.merge(delivery_key: key), headers: headers
      expect(workflow.reload.ready_execution_phase).to be_nil

      get path, headers: headers
      post "#{path}/decision", params: params.merge(delivery_key: data.fetch("delivery_key")), headers: headers
      expect(response).to have_http_status(:ok)
      expect(workflow.reload.ready_execution_phase).to eq("autopilot")
    end

    it "approves a plan" do
      workflow = planned_workflow

      post "/cli/v1/approvals/agent_plan/#{workflow.id}/decision", params: { decision: "approve" }, headers: headers

      expect(response).to have_http_status(:ok)
      expect(data).to include("key" => "agent_plan:#{workflow.id}", "decision" => "approve")
      expect(workflow.reload.approved_at).to be_present
    end

    it "refuses a rejection without a reason" do
      workflow = planned_workflow

      post "/cli/v1/approvals/agent_plan/#{workflow.id}/decision", params: { decision: "reject" }, headers: headers

      expect(response).to have_http_status(:unprocessable_content)
      expect(response.parsed_body.dig("error", "code")).to eq("R422-APPROVAL-002")
      expect(workflow.reload.approved_at).to be_nil
    end

    it "sends the plan back with a reason" do
      workflow = planned_workflow

      post "/cli/v1/approvals/agent_plan/#{workflow.id}/decision",
           params: { decision: "reject", text: "Split it in two" }, headers: headers

      expect(response).to have_http_status(:ok)
      expect(workflow.reload.approved_at).to be_nil
    end

    it "replies to the agent with the picked answers first" do
      ticket = create(:ticket, organization:, project:, reviewer: owner)
      clarification = create(:agent_clarification, workflow: create(:agent_workflow, ticket:))

      post "/cli/v1/approvals/clarification/#{clarification.id}/decision",
           params: { decision: "reply", answers: { "1" => "default" }, text: "And log it" }, headers: headers

      expect(response).to have_http_status(:ok)
      expect(ticket.comments.order(:created_at).last.body).to eq("1. default\nAnd log it")
    end

    it "answers 404 for a card of another organization" do
      other = create(:organization)
      foreign = create(:ticket, organization: other, project: create(:project, organization: other))

      post "/cli/v1/approvals/review/#{foreign.id}/decision", params: { decision: "approve" }, headers: headers

      expect(response).to have_http_status(:not_found)
    end
  end

  describe "POST deferral" do
    it "defers the card to tomorrow morning without deciding it" do
      workflow = planned_workflow

      post "/cli/v1/approvals/agent_plan/#{workflow.id}/deferral", headers: headers

      expect(response).to have_http_status(:ok)
      expect(data["until_at"]).to be_present
      expect(Home::Deferral.live_keys_for(owner, organization:)).to include("agent_plan:#{workflow.id}")
      expect(workflow.reload.approved_at).to be_nil
    end

    it "answers 404 for a card that is not mine" do
      post "/cli/v1/approvals/agent_plan/#{SecureRandom.uuid}/deferral", headers: headers

      expect(response).to have_http_status(:not_found)
      expect(Home::Deferral.count).to eq(0)
    end
  end

  it "CYRA-1426 hides paused work unless explicitly requested" do
    workflow = planned_workflow(title: "Deferred rollout")
    post "/cli/v1/approvals/agent_plan/#{workflow.id}/deferral", headers: headers
    expect(response).to have_http_status(:ok)
    project.update!(paused: true)
    get "/cli/v1/approvals", headers: headers
    expect(response.body).not_to include("Deferred rollout")
    expect(response.parsed_body.fetch("meta")).to include("total" => 0, "deferred_count" => 0)
    get "/cli/v1/approvals", headers:, params: { include_paused: "1" }
    expect(response.body).to include("Deferred rollout")
    expect(response.parsed_body.fetch("meta")).to include("total" => 1, "deferred_count" => 1)
  end

  describe "GET /cli/v1/approvals/summary" do
    def finished(project, at:, status: :approved)
      ticket = create(:ticket, project:, organization:)
      workflow = create(:agent_workflow, ticket:)
      create(:agent_attempt, organization:, workflow:, status:, started_at: at - 5.minutes, finished_at: at)
      ticket
    end

    it "requires a valid device session" do
      get "/cli/v1/approvals/summary"
      expect(response).to have_http_status(:unauthorized)
    end

    it "reports zero counts without inventing a delivery" do
      get "/cli/v1/approvals/summary", headers: headers
      expect(response).to have_http_status(:ok)
      expect(data).to include("awaiting" => 0, "stalled" => 0, "last_finished" => nil)
      expect(Time.iso8601(data.fetch("generated_at"))).to be_within(2.seconds).of(Time.current)
    end

    it "counts decisions and stopped reviews without returning the cards" do
      blocked_workflow
      planned_workflow
      get "/cli/v1/approvals/summary", headers: headers
      expect(data).to include("awaiting" => 2, "stalled" => 1)
      expect(data.keys).to contain_exactly("awaiting", "stalled", "last_finished", "generated_at")
    end

    it "excludes a decision waiting for someone else to answer" do
      ticket = blocked_workflow.ticket
      comment = ticket.comments.create!(body: "Please clarify", author: owner)
      Ticketing::Event.create!(organization:, ticket:, actor: owner, actor_name: owner.name,
                               action: Home::Approvals::Decide::ASK_ACTION, data: { "comment_id" => comment.id })

      get "/cli/v1/approvals/summary", headers: headers
      expect(data).to include("awaiting" => 0, "stalled" => 0)
    end

    it "only reports the last approved attempt from a visible active project" do
      member = create(:account)
      create(:membership, account: member, organization:, role: :member)
      create(:project_membership, account: member, project:)
      at = 1.hour.ago
      ticket = finished(project, at:)
      finished(project, at: 15.minutes.ago, status: :failed)
      finished(create(:project, organization:), at: 10.minutes.ago)
      paused = create(:project, organization:, paused: true)
      create(:project_membership, account: member, project: paused)
      finished(paused, at: 5.minutes.ago)

      get "/cli/v1/approvals/summary", headers: { "Authorization" => "Bearer #{token_for(member)}" }
      expect(data.fetch("last_finished")).to eq(
        "ticket" => { "id" => ticket.id, "code" => ticket.code, "title" => ticket.title },
        "finished_at" => at.utc.iso8601
      )
    end
  end
end
