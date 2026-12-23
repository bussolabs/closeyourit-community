# frozen_string_literal: true

require "rails_helper"

# A triage may attach the plan of a small ticket: when it passes every rule of the fast lane the work goes
# straight to the code, otherwise it is ignored and the planner runs as always.
RSpec.describe Agents::Attempts::Effects::Triage do
  let(:organization) { create(:organization) }
  let(:project) { create(:project, organization:, fast_lane: "on") }
  let!(:repository) { create(:github_repository, project:) }
  let(:ticket) { create(:ticket, organization:, project:, title: "Fix the label of the save button", with_agent_workflow: true) }
  let(:workflow) { ticket.agent_workflow.tap { |flow| flow.update!(triage_started_at: 1.minute.ago, ticket_snapshot_digest: "snapshot") } }
  let(:attempt) { create(:agent_attempt, organization:, workflow:, phase: "triage") }
  let(:paths) { [ "app/views/items/_form.html.erb" ] }
  let(:direct_plan) do
    source = { "path" => paths.first, "line" => 1, "reason" => "The label lives here." }
    { "plan" => { "summary" => "Change one label.", "rationale" => [ "One string." ], "risks" => [], "open_points" => [],
                  "sources" => [ source ],
                  "work_items" => [ { "id" => "WI-1", "title" => "Change the label", "description" => "One string.",
                                      "files" => paths.map { |path| source.merge("path" => path) }, "dependencies" => [] } ] },
      "item_verifications" => ticket.reload.acceptance_items.map do |item|
        { "code" => item.code, "revision" => item.revision,
          "verification" => { "kind" => "test", "how" => "The view test reads the label." } }
      end,
      "proposed_items" => [], "notes" => [] }
  end

  def deliver(risk: "low", plan: direct_plan)
    result = { "contract_version" => 2, "code" => ticket.code, "category" => "ui", "capabilities" => [ "ui" ], "risk" => risk,
               "requires_human_approval" => false, "reasons" => [ "Area: ui" ], "state" => "workable", "direct_plan" => plan }.compact
    described_class.new(attempt:, host: attempt.host, payload: { "result" => result }).call
    workflow.reload
  end

  shared_examples "the ordinary round" do
    it "leaves the ticket to the planner" do
      expect(workflow.ready_execution_phase).to eq("planner")
      expect(workflow).to have_attributes(planned_at: nil, approved_at: nil)
      expect(workflow.triaged_at).to be_present
      expect(workflow.plans).to be_empty
      expect(Ticketing::Event.where(ticket:).where("action LIKE 'plan_fast_lane_%'")).to be_empty
    end
  end

  it "takes a small low-risk ticket straight to the code" do
    deliver

    plan = workflow.plans.sole
    expect(workflow).to have_attributes(frozen_plan_id: plan.id, approved_by_id: nil)
    expect(workflow.approved_at).to be_present
    expect(plan).to have_attributes(contract_version: 3, attempt_id: attempt.id)
    expect(workflow.ready_execution_phase).to eq("autopilot")
    expect(Agents::Plans::FastLane.taken?(workflow)).to be(true)
  end

  context "without an attached plan" do
    before { deliver(plan: nil) }

    it_behaves_like "the ordinary round"
  end

  context "when the triage does not say low risk" do
    before { deliver(risk: "medium") }

    it_behaves_like "the ordinary round"
  end

  context "when the plan touches the data structure" do
    let(:paths) { [ "db/migrate/20260101000000_add_x.rb" ] }

    before { deliver }

    it_behaves_like "the ordinary round"
  end

  context "when the plan leaves an item of the ticket unproven" do
    before { deliver(plan: direct_plan.merge("item_verifications" => direct_plan["item_verifications"].drop(1))) }

    it_behaves_like "the ordinary round"
  end

  context "when the plan is malformed" do
    before { deliver(plan: { "plan" => "change the label" }) }

    it_behaves_like "the ordinary round"
  end

  [ nil, "dry_run" ].each do |mode|
    context "when the fast lane of the project is #{mode || 'off'}" do
      before do
        project.update!(fast_lane: mode)
        deliver
      end

      it_behaves_like "the ordinary round"
    end
  end
end
