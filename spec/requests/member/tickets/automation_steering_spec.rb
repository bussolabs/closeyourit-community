# frozen_string_literal: true

require "rails_helper"

# CYRA-1134 — Pause, Resume and Stop on the Automation tab: only while a machine holds the ticket, and only
# for whoever manages the agents.
RSpec.describe "Member ticket automation steering", type: :request do
  let(:organization) { create(:organization) }
  let(:project) { create(:project, organization:) }
  let(:ticket) { create(:ticket, organization:, project:, with_agent_workflow: true) }
  let(:host) { create(:agent_host, organization:, hostname: "minion-1.local") }
  let(:manager) { create(:account, name: "Ada Rossi") }

  def lease!(**attributes)
    create(:agent_lease, organization:, ticket:, host:, run_id: "run-42", expires_at: 1.hour.from_now, **attributes)
  end

  def tab = get(member_ticket_path(ticket, tab: "automation"))

  def sign_in(who)
    post login_path, params: { email: who.email, password: "Secret123!" }
  end

  context "with agents.manage" do
    before do
      create(:membership, organization:, account: manager, role: :member)
      create(:project_membership, project:, account: manager)
      create(:account_permission, account: manager, organization:, permission_key: "agents.manage")
      sign_in(manager)
    end

    it "pauses, resumes and stops a machine's work, each written in the history" do
      lease!
      tab
      expect(response.body).to include('data-test="automation-pause"', 'data-test="automation-stop"')

      post member_ticket_automation_work_pause_path(ticket, confirm: 1)
      expect(response).to redirect_to(member_ticket_path(ticket, tab: "automation"))
      expect(flash[:notice]).to eq(I18n.t("member.tickets.automation.steering.paused_notice"))
      tab
      expect(response.body).to include('data-test="automation-resume"', 'data-test="automation-paused"')

      delete member_ticket_automation_work_pause_path(ticket, confirm: 1)
      expect(flash[:notice]).to eq(I18n.t("member.tickets.automation.steering.resumed_notice"))

      post member_ticket_automation_work_stop_path(ticket, confirm: 1)
      expect(flash[:notice]).to eq(I18n.t("member.tickets.automation.steering.stopped_notice"))
      expect(ticket.agent_lease.reload).to be_stop_requested
      expect(ticket.agent_workflow.reload.blocked_kind).to eq("stopped_by_person")

      actions = Ticketing::Event.where(ticket:).where("action LIKE 'agent_work_%'").order(:created_at).pluck(:action)
      expect(actions).to eq(%w[agent_work_paused agent_work_resumed agent_work_stopped])
      expect(Ticketing::Event.where(ticket:, action: "agent_work_stopped").sole.actor).to eq(manager)
    end

    it "says the stop is on its way and the work is stopped" do
      lease!
      post member_ticket_automation_work_stop_path(ticket, confirm: 1)

      tab
      expect(response.body).to include('data-test="automation-stop-requested"')
      expect(response.body).not_to include('data-test="automation-stop"')
      expect(response.body).to include(
        CGI.escapeHTML(I18n.t("member.tickets.automation.blocked.body_work_stopped_person", name: "Ada Rossi"))
      )
    end

    it "asks for the confirmation before stopping" do
      lease!
      post member_ticket_automation_work_stop_path(ticket)

      expect(response).to have_http_status(:unprocessable_content)
      expect(ticket.agent_lease.reload).not_to be_stop_requested
    end

    it "shows nothing on a ticket no machine holds" do
      tab

      expect(response.body).not_to include('data-test="automation-steering"')
    end

    it "leaves a person's own lease alone" do
      lease = create(:agent_lease, organization:, ticket:, host: nil, agent: nil, account: manager)

      tab
      expect(response.body).not_to include('data-test="automation-steering"')

      post member_ticket_automation_work_stop_path(ticket, confirm: 1)
      expect(flash[:alert]).to be_present
      expect(lease.reload).not_to be_stop_requested
    end
  end

  context "without agents.manage" do
    let(:viewer) { create(:account) }

    before do
      create(:membership, organization:, account: viewer, role: :member)
      create(:project_membership, project:, account: viewer)
      sign_in(viewer)
    end

    it "sees neither Pause nor Stop, and a direct request is refused" do
      lease = lease!

      tab
      expect(response).to have_http_status(:ok)
      expect(response.body).not_to include('data-test="automation-steering"')

      post member_ticket_automation_work_stop_path(ticket, confirm: 1)
      expect(response).to have_http_status(:redirect)
      expect(lease.reload).not_to be_stop_requested
      expect(Ticketing::Event.where(ticket:, action: "agent_work_stopped")).to be_empty
    end
  end
end
