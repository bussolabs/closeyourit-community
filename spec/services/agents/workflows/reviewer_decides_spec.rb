# frozen_string_literal: true

require "rails_helper"

# CYRA-1374 — where the project or its group switches it on, the ticket's reviewer decides on its
# automated work as the effective CTO does.
RSpec.describe "Reviewer decides on automated work" do
  let(:organization) { create(:organization) }
  let(:group) { create(:group, organization:) }
  let(:project) { create(:project, organization:, group:) }
  let(:cto) { member_of_project }
  let(:reviewer) { member_of_project }
  let(:stranger) { member_of_project }
  let(:ticket) { create(:ticket, organization:, project:, reviewer:, with_agent_workflow: true) }
  let(:workflow) { ticket.agent_workflow }

  before { organization.update!(cto:) }

  def member_of_project
    create(:account).tap do |account|
      create(:membership, account:, organization:)
      create(:project_membership, account:, project:)
    end
  end

  def plan!
    attempt = create(:agent_attempt, organization:, workflow:)
    Agents::Plan.create!(workflow:, attempt:, technical_analysis: "Plan", scenarios: [],
                         definition_of_done: [ "RSpec" ], notes: [], ticket_snapshot_digest: "snapshot")
    workflow.update!(triaged_at: 2.minutes.ago, planned_at: Time.current)
  end

  describe "Ticketing::Ticket#automation_decider?" do
    it "is the effective CTO alone while the switch is off" do
      expect(ticket.automation_decider?(cto)).to be(true)
      expect(ticket.automation_decider?(reviewer)).to be(false)
    end

    it "adds the reviewer when the project switches it on" do
      project.update!(reviewer_can_decide: true)

      expect(ticket.automation_decider?(reviewer)).to be(true)
      expect(ticket.automation_decider?(stranger)).to be(false)
      expect(ticket.automation_decider?(nil)).to be(false)
    end

    it "adds the reviewer when the group switches it on" do
      group.update!(reviewer_can_decide: true)

      expect(ticket.automation_decider?(reviewer)).to be(true)
    end
  end

  describe "the decision gate" do
    before { plan! }

    it "refuses the reviewer while the switch is off" do
      expect(Agents::Workflows::ApprovePlan.call(workflow:, actor: reviewer).error.code).to eq("R403-WORKFLOW-001")
    end

    it "lets the reviewer approve the plan when the group switches it on" do
      group.update!(reviewer_can_decide: true)

      expect(Agents::Workflows::ApprovePlan.call(workflow:, actor: reviewer)).to be_ok
      expect(workflow.reload.approved_by).to eq(reviewer)
    end

    it "still refuses someone who is neither CTO nor reviewer" do
      project.update!(reviewer_can_decide: true)

      expect(Agents::Workflows::ApprovePlan.call(workflow:, actor: stranger).error.code).to eq("R403-WORKFLOW-001")
    end

    it "lets the reviewer decide on a project without any CTO" do
      organization.update!(cto: nil)
      project.update!(reviewer_can_decide: true)

      expect(Agents::Workflows::ApprovePlan.call(workflow:, actor: reviewer)).to be_ok
    end
  end

  describe "the approvals queue" do
    let(:visible_projects) { Projects::Project.where(id: project.id) }
    let(:visible_tickets) { Ticketing::Ticket.where(project_id: project.id) }

    before { plan! }

    def keys_for(account)
      Home::Approvals::Queue.call(account:, organization:, visible_projects:, visible_tickets:).items.map(&:key)
    end

    it "shows the plan to the reviewer only when the switch is on" do
      expect(keys_for(reviewer)).not_to include("agent_plan:#{workflow.id}")

      project.update!(reviewer_can_decide: true)

      expect(keys_for(reviewer)).to include("agent_plan:#{workflow.id}")
      expect(keys_for(stranger)).not_to include("agent_plan:#{workflow.id}")
    end

    it "reads a selection for the reviewer without one group query per row" do
      group.update!(reviewer_can_decide: true)
      other_project = create(:project, organization:, group:)
      create(:project_membership, account: reviewer, project: other_project)
      other = create(:ticket, organization:, project: other_project, reviewer:, with_agent_workflow: true)
      other.agent_workflow.update!(triaged_at: 2.minutes.ago, planned_at: Time.current)
      projects = Projects::Project.where(id: [ project.id, other_project.id ])
      keys = [ workflow, other.agent_workflow ].map { |item| "agent_plan:#{item.id}" }

      Prosopite.scan
      cards = Home::Approvals::Detail.call_many(account: reviewer, organization:, visible_projects: projects,
                                                visible_tickets: Ticketing::Ticket.where(project_id: projects.select(:id)), keys:)
      Prosopite.finish

      expect(cards.values).to all(be_present)
    end
  end
end
