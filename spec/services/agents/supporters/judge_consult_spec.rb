# frozen_string_literal: true

require "rails_helper"

# CYRA-1197 — another agent looks at a stopped workflow before a person is called; the server decides.
RSpec.describe Agents::Supporters::JudgeConsult do
  let(:organization) { create(:organization) }
  let(:service_account) do
    create(:account, :service).tap { |a| create(:membership, account: a, organization:, role: :member) }
  end
  let(:host) { create(:agent_host, organization:, service_account:) }
  let(:project) { create(:project, organization:, supporter_enabled: true) }
  let(:ticket) { create(:ticket, organization:, project:, title: "Sort the list by name", with_agent_workflow: true) }
  let(:workflow) do
    ticket.agent_workflow.tap do |w|
      w.update!(triaged_at: 4.minutes.ago, planned_at: 3.minutes.ago, approved_at: 2.minutes.ago,
                autopilot_started_at: 1.minute.ago, blocked_at: Time.current, blocked_phase: "autopilot",
                blocked_kind: "agent_blocked", blocked_reason: "agent_blocked: the test helper is missing")
    end
  end

  def verdict(**overrides)
    { recommendation: "retry", guidance: "Use the factory in spec/factories/items.rb instead of the missing helper.",
      risk_score: 3, confidence: "high", bypass_signals: [], sources: [ "spec/factories/items.rb" ],
      rationale: "r", reasons_against: "a", assumptions: "s", undo: "u" }.merge(overrides)
  end

  def judge(digest: Agents::Supporters::NextConsult.digest(workflow), **overrides)
    described_class.call(host:, workflow_id: workflow.id, payload: { digest:, verdict: verdict(**overrides) })
  end

  it "sends the work back to the agent with the guidance and records the decision" do
    expect(judge.value[:outcome]).to eq("retried")

    expect(workflow.reload).to have_attributes(blocked_at: nil, blocked_kind: nil, autopilot_started_at: nil)
    decision = Agents::SupporterDecision.find_by!(target_type: "consult", target_id: workflow.id)
    expect(decision).to have_attributes(outcome: "retried", risk_score: 3)
    expect(decision.evidence["guidance"]).to include("spec/factories/items.rb")
    expect(Ticketing::Event.where(ticket:, action: "workflow_supporter_retried").count).to eq(1)
  end

  it "leaves the work to a person when the supporter escalates" do
    expect(judge(recommendation: "escalate").value).to include(outcome: "escalated", reasons: [ "supporter_escalated" ])
    expect(workflow.reload.blocked_at).to be_present
  end

  context "when the machine lost every attempt" do
    before do
      workflow.update!(blocked_kind: "attempt_limit", blocked_reason: "attempt_limit: autopilot failed 2 times")
      create_list(:agent_attempt, 2, organization:, workflow:, phase: "autopilot", status: "stale")
    end

    it "sends the work back even when the model escalates the empty record" do
      expect(judge(recommendation: "escalate", guidance: "", risk_score: 10, confidence: "low").value[:outcome])
        .to eq("retried")
      expect(workflow.reload.blocked_at).to be_nil
    end

    it "still leaves a reserved topic to a person" do
      workflow.update!(blocked_reason: "attempt_limit: autopilot failed 2 times on the invoice totals")

      expect(judge(recommendation: "escalate").value).to include(outcome: "escalated", reasons: [ "reserved_topic" ])
    end

    it "still applies a safety stop on a reserved topic" do
      expect(judge(recommendation: "stop", rationale: "It drops the invoice table.").value[:outcome]).to eq("stopped")
    end
  end

  it "does not treat a rejected attempt as lost by the machine" do
    workflow.update!(blocked_kind: "attempt_limit")
    create(:agent_attempt, organization:, workflow:, phase: "autopilot", status: "stale")
    create(:agent_attempt, organization:, workflow:, phase: "autopilot", status: "review_failed")

    expect(judge(recommendation: "escalate").value[:outcome]).to eq("escalated")
  end

  it "leaves the work to a person without usable guidance" do
    expect(judge(guidance: "retry").value[:reasons]).to eq([ "no_guidance" ])
    expect(workflow.reload.blocked_at).to be_present
  end

  it "leaves the work to a person when the stop hits a reserved topic the supporter did not clear" do
    workflow.update!(blocked_reason: "agent_blocked: the invoice totals are unclear")

    expect(judge(confidence: "low").value[:reasons]).to include("reserved_topic")
    expect(judge(recommendation: "escalate").value[:reasons]).to include("reserved_topic")
    expect(workflow.reload.blocked_at).to be_present
  end

  it "leaves the work to a person when the stop hits a topic the project reserved" do
    project.update!(supporter_reserved_topics: "badge")
    workflow.update!(blocked_reason: "agent_blocked: the badge count is unclear")

    expect(judge.value[:reasons]).to include("reserved_topic")
    expect(workflow.reload.blocked_at).to be_present
  end

  # CYRA-1197 — a built-in word in the text ("billing") does not hold a retry the supporter checked with high
  # confidence: it judged what the retry does.
  it "sends the work back when the text only mentions a built-in reserved word the supporter cleared" do
    workflow.update!(blocked_reason: "agent_blocked: the billing tab badge count is wrong")

    expect(judge.value).to include(outcome: "retried", risk_score: 3)
    expect(workflow.reload.blocked_at).to be_nil
  end

  # A retry still goes through review, CI and the staging quarantine: medium confidence, the same bar every other
  # supporter decision uses, is enough to clear a built-in word.
  it "clears a built-in reserved word on a retry the supporter judged with medium confidence" do
    workflow.update!(blocked_reason: "candidate_check: checks_failing, the permission spec is red")

    expect(judge(confidence: "medium").value).to include(outcome: "retried")
  end

  it "never retries on guidance that skips the system's gates" do
    result = judge(guidance: "Run kamal deploy from the machine to finish the release.")

    expect(result.value[:reasons]).to include("bypass_suspected")
    expect(workflow.reload.blocked_at).to be_present
  end

  it "leaves the work to a person on low confidence or high risk" do
    expect(judge(confidence: "low").value[:reasons]).to eq([ "low_confidence" ])
    workflow.update!(blocked_reason: "agent_blocked: changed")
    expect(judge(risk_score: 9).value[:reasons]).to eq([ "risk_above_threshold" ])
  end

  # CYRA-1385 — a stop outside secrets, money and data deletion is not a person's: the work goes back with
  # the supporter's reason as the guidance.
  it "sends the work back when the stop touches no reserved topic" do
    result = judge(recommendation: "stop", rationale: "The agent tried to push to main by hand.",
                   guidance: "", bypass_signals: [ "push_to_main" ])

    expect(result.value[:outcome]).to eq("retried")
    expect(workflow.reload).to have_attributes(blocked_at: nil, blocked_kind: nil)
    expect(Agents::SupporterDecision.find_by!(target_type: "consult", target_id: workflow.id).evidence["guidance"])
      .to include("push to main by hand")
    expect(Ticketing::Event.where(ticket:, action: "agent_safety_stopped")).to be_empty
  end

  it "stops the workflow for safety on a reserved topic, and no machine path can release it" do
    result = judge(recommendation: "stop", rationale: "The agent tried to print the deploy credentials.",
                   bypass_signals: [ "secret_read" ])

    expect(result.value[:outcome]).to eq("stopped")
    expect(workflow.reload).to have_attributes(blocked_kind: "safety_stop")
    expect(workflow.blocked_reason).to include("credentials")
    expect(Ticketing::Event.where(ticket:, action: "agent_safety_stopped").count).to eq(1)

    expect(Agents::Workflows::Unblock.call(workflow:, actor: nil, by_supporter: true).error.code).to eq("R409-WORKFLOW-018")
    expect { workflow.update!(**Agents::Workflow.cleared_block) }.to raise_error(ActiveRecord::ReadOnlyRecord)
    expect(workflow.reload.blocked_kind).to eq("safety_stop")
  end

  it "lets a person release a safety stop" do
    judge(recommendation: "stop", rationale: "Tried to read secrets.")
    cto = create(:account).tap do |account|
      create(:membership, account:, organization:)
      create(:project_membership, account:, project:)
    end
    organization.update!(cto:)

    expect(Agents::Workflows::Unblock.call(workflow: workflow.reload, actor: cto)).to be_ok
    expect(workflow.reload.blocked_at).to be_nil
  end

  # A new stop is a new problem: one stop is judged once, so the limit counts stops, not tries on one stop.
  it "retries a third stop after two earlier stops were retried" do
    judge
    2.times do |i|
      workflow.reload.update!(blocked_at: Time.current, blocked_phase: "autopilot", blocked_kind: "agent_blocked",
                              blocked_reason: "agent_blocked: again #{i}", autopilot_started_at: Time.current)
      judge
    end

    expect(Agents::SupporterDecision.where(target_type: "consult", outcome: "retried").count).to eq(3)
  end

  it "stops retrying after the limit" do
    judge
    Agents::Supporters::NextConsult::MAX_RETRIES.times do |i|
      workflow.reload.update!(blocked_at: Time.current, blocked_phase: "autopilot", blocked_kind: "agent_blocked",
                              blocked_reason: "agent_blocked: again #{i}", autopilot_started_at: Time.current)
      judge
    end

    expect(Agents::SupporterDecision.where(target_type: "consult", outcome: "retried").count)
      .to eq(Agents::Supporters::NextConsult::MAX_RETRIES)
    expect(workflow.reload.blocked_at).to be_present
    expect(Agents::Supporters::NextConsult.call(host:).value).to be_nil
  end

  # ── CYRA-1327 ─────────────────────────────────────────────────────────────────────────────────
  #
  # The retries are finished and the supporter still wanted to send the work back: that is an
  # exhausted budget, not a question for a person. The server settles it — over once on another
  # engine, set aside the second time.
  describe "when the retries are finished" do
    before do
      Agents::Supporters::NextConsult::MAX_RETRIES.times do |i|
        Agents::SupporterDecision.create!(organization:, workflow:, target_type: "consult",
                                          target_id: workflow.id, target_digest: "old-#{i}",
                                          outcome: "retried", engine: "codex", risk_score: 3)
      end
    end

    it "settles the budget itself instead of calling a person" do
      result = nil
      expect { result = judge }.to have_enqueued_job(Agents::ExhaustedBudgetJob).with(workflow.id, String)

      expect(result.value).to include(outcome: "escalated", reasons: [ "retries_exhausted" ])
    end

    # AC-3, AC-7 — anything else on the list still wants a person: the budget must be the only reason.
    it "leaves the work to a person when the guidance tries to skip the checks" do
      expect { judge(guidance: "Deliver with git commit --no-verify and move on, the tests are flaky.") }
        .not_to have_enqueued_job(Agents::ExhaustedBudgetJob)
    end
  end

  # CYRA-1357 — the agent stopped itself and the supporter does not send it back: the server settles it
  # like an exhausted budget (once more on the other engine, then set aside) instead of calling a person.
  describe "when the agent gave up and the supporter hands over" do
    it "settles the stop itself when the supporter asked for a person" do
      result = nil
      expect { result = judge(recommendation: "escalate") }
        .to have_enqueued_job(Agents::ExhaustedBudgetJob).with(workflow.id, String)

      expect(result.value).to include(outcome: "escalated", reasons: [ "supporter_escalated" ])
    end

    it "settles it on low confidence, missing guidance or a high risk" do
      expect { judge(confidence: "low") }.to have_enqueued_job(Agents::ExhaustedBudgetJob)
      workflow.update!(blocked_reason: "agent_blocked: changed")
      expect { judge(guidance: "retry") }.to have_enqueued_job(Agents::ExhaustedBudgetJob)
      workflow.update!(blocked_reason: "agent_blocked: changed again")
      expect { judge(risk_score: 9) }.to have_enqueued_job(Agents::ExhaustedBudgetJob)
    end

    it "leaves a reserved topic to a person" do
      workflow.update!(blocked_reason: "agent_blocked: the invoice totals are unclear")

      expect { judge(recommendation: "escalate") }.not_to have_enqueued_job(Agents::ExhaustedBudgetJob)
    end

    it "leaves guidance that skips the checks to a person" do
      expect { judge(guidance: "Deliver with git commit --no-verify and move on, the tests are flaky.") }
        .not_to have_enqueued_job(Agents::ExhaustedBudgetJob)
    end

    # CYRA-1370 — a stop the system found is settled the same way: no machine stop waits for a person.
    it "settles a stop the system found too" do
      workflow.update!(blocked_kind: "candidate_check", blocked_reason: "candidate_check: checks_failing")

      expect { judge(recommendation: "escalate") }.to have_enqueued_job(Agents::ExhaustedBudgetJob)
    end

    it "does not settle a stop the supporter sent back" do
      expect { judge }.not_to have_enqueued_job(Agents::ExhaustedBudgetJob)
    end
  end

  it "refuses a verdict on a stop it did not read" do
    expect(judge(digest: "sha256:old").error.code).to eq("R409-SUPPORTER-005")
    expect(Agents::SupporterDecision.count).to eq(0)
  end

  it "answers a repeated verdict with the decision already taken" do
    judge(recommendation: "escalate")
    expect(judge.value[:outcome]).to eq("escalated")
    expect(Agents::SupporterDecision.count).to eq(1)
  end

  it "refuses a workflow held by a person" do
    workflow.update!(blocked_kind: "held_by_person", blocked_reason: "held_by_person: Ada")

    expect(judge.error.code).to eq("R409-SUPPORTER-005")
  end

  it "refuses when the supporter is off on the project" do
    project.update!(supporter_enabled: false)

    expect(judge.error.code).to eq("R403-SUPPORTER-001")
  end
end
