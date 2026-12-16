# frozen_string_literal: true

require "rails_helper"

# CYRA-1221 — AC-8: a plan the supporter approved alone shows it on the ticket, with the list of reserved topics it
# touched, and waits «To review» until a person marks it seen, like the supporter's answers.
RSpec.describe "Member supporter plan review", type: :request do
  let(:organization) { create(:organization) }
  let(:project) { create(:project, organization:, supporter_enabled: true) }
  let(:ticket) { create(:ticket, organization:, project:, title: "Sort the list by rank", with_agent_workflow: true) }
  let(:workflow) { ticket.agent_workflow.tap { |w| w.update!(triaged_at: 2.minutes.ago, planned_at: 1.minute.ago) } }
  let(:owner) do
    create(:account).tap do |account|
      create(:membership, :owner, organization:, account:)
      create(:project_membership, account:, project:)
    end
  end
  let(:service_account) do
    create(:account, :service).tap { |a| create(:membership, account: a, organization:, role: :member) }
  end
  let(:host) { create(:agent_host, organization:, service_account:) }
  let!(:plan) do
    Agents::Plan.create!(workflow:, attempt: create(:agent_attempt, organization:, workflow:),
                         technical_analysis: "Add a new column rank to items, then sort the list by it.", scenarios: [],
                         definition_of_done: [ "The list is sorted" ], notes: [], ticket_snapshot_digest: "snapshot")
  end

  def supporter_approves!
    Agents::Supporters::JudgePlan.call(host:, plan_id: plan.id, payload: {
      "digest" => Agents::Supporters::NextPlan.digest(plan),
      "verdict" => { "recommendation" => "approve", "risk_score" => 3, "confidence" => "high",
                     "touched_paths" => [ "db/migrate/20261104000000_add_rank.rb" ], "rationale" => "Additive." }
    })
    Agents::SupporterDecision.find_by!(target_type: "plan", target_id: plan.id)
  end

  before { post login_path, params: { email: owner.email, password: "Secret123!" } }

  it "shows the plan approved alone as to review, with the list it touched" do
    expect(supporter_approves!).to have_attributes(outcome: "approved", seen_at: nil)

    get member_ticket_path(ticket, tab: "automation")

    expect(response.body).to include('data-test="automation-plan-supporter-approved"',
                                      'data-test="automation-plan-reserved-tier-guarded"',
                                      'data-test="automation-plan-to-review"', 'data-test="automation-plan-mark-seen"')
  end

  it "marks the plan seen and goes back to the automation tab" do
    decision = supporter_approves!

    patch seen_member_ticket_supporter_decision_path(ticket, decision)

    expect(response).to redirect_to(member_ticket_path(ticket, tab: "automation"))
    expect(decision.reload.seen_by).to eq(owner)
    expect(Agents::SupporterDecision.to_review).to be_empty

    get member_ticket_path(ticket, tab: "automation")
    expect(response.body).to include('data-test="automation-plan-supporter-approved"')
    expect(response.body).not_to include('data-test="automation-plan-to-review"')
  end
end
