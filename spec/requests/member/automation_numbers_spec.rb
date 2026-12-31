# frozen_string_literal: true

require "rails_helper"

# The numbers of the automatic round: one table, a row per project, the last 30 days.
RSpec.describe "Member::AutomationNumbers", type: :request do
  let(:org) { create(:organization) }
  let(:owner) { create(:account) }
  let(:member) { create(:account) }
  let!(:alpha) { create(:project, organization: org, name: "Alpha") }
  let!(:beta) { create(:project, organization: org, name: "Beta") }

  before do
    create(:membership, account: owner, organization: org, role: :owner)
    create(:membership, account: member, organization: org, role: :member)
  end

  def sign_in(account)
    post login_path, params: { email: account.email, password: "Secret123!" }
  end

  it "counts repeated actions once per ticket in the distinct total and excludes automatic events" do
    ticket = create(:ticket, organization: org, project: alpha, with_agent_workflow: true)
    # Multiple history entries on the same delivery.
    allow_n_plus_one do
      [ owner, owner, nil ].each do |actor|
        Ticketing::RecordActivity.call(ticket:, actor:, action: "review_rejected", data: { reason: "Missing checks" })
      end
      Ticketing::RecordActivity.call(ticket:, actor: owner, action: "review_approved").update!(created_at: 31.days.ago)
    end
    sign_in(owner)
    get member_automation_numbers_path
    rows = doc.css("[data-test='intervention']")
    cause = doc.at_css("[data-test='cause']")
    expect(cause.text).to include("missing checks", ticket.code)
    expect(cause.at_css("a")["href"]).to eq(member_ticket_path(ticket, tab: "automation"))
    expect(rows.size).to eq(1)
    expect(rows.first.at_css("dd").text.scan(/\d+/)).to eq(%w[2 1])
  end

  it "omits interventions outside the project filter" do
    ticket = create(:ticket, organization: org, project: beta, with_agent_workflow: true)
    Ticketing::RecordActivity.call(ticket:, actor: owner, action: "workflow_unblocked", data: { kind: "attempt_limit" })
    sign_in(owner)
    get member_automation_numbers_path, params: { q: "Alpha" }
    expect(doc.css("[data-test='cause']")).to be_empty
    expect(doc.css("[data-test='intervention']")).to be_empty
  end

  def finished(project, approved_by: nil)
    ticket = create(:ticket, organization: org, project:, with_agent_workflow: true)
    ticket.agent_workflow.update!(completed_at: 1.day.ago, created_at: 1.day.ago - 3.hours, approved_by:)
  end

  # A method, not a let: one example reads two responses.
  def doc = Nokogiri::HTML(response.body)

  def row_names = doc.css("[data-test='automation-numbers-row'] [data-test='automation-numbers-project']").map { |node| node.text.strip }

  it "shows the workflows resumed after a supporter answer per visible project" do
    flow = create(:ticket, organization: org, project: beta, with_agent_workflow: true).agent_workflow
    Agents::SupporterDecision.create!(organization: org, workflow: flow, target_type: "question", outcome: "answered",
                                      target_id: SecureRandom.uuid, target_digest: "answer", engine: "claude",
                                      risk_score: 2, created_at: 2.days.ago)
    create(:agent_attempt, organization: org, workflow: flow, phase: "autopilot", status: :approved)
    sign_in(owner)
    get member_automation_numbers_path, params: { sort: "-resumed" }

    expect(doc.css("[data-test='automation-numbers-resumed']").map { |cell| cell.text.strip }).to eq(%w[1 0])
  end

  it "compares costs for completed workflows in the selected projects" do
    flow = create(:ticket, organization: org, project: beta, with_agent_workflow: true).agent_workflow
    flow.update!(completed_at: 1.day.ago)
    create(:agent_attempt, organization: org, workflow: flow, model: "engine-one", cost_usd: 2,
                           started_at: 3.days.ago, finished_at: 2.days.ago, status: :approved)
    sign_in(owner)
    get member_automation_numbers_path
    expect(doc.at_css("[data-test='engine']").text).to include("engine-one", "2.000000")
    get member_automation_numbers_path, params: { q: "Alpha" }
    expect(doc.css("[data-test='engine']")).to be_empty
  end

  it "sends an anonymous visitor to the login" do
    get member_automation_numbers_path
    expect(response).to redirect_to(login_path)
  end

  it "keeps out a member without the agents permission" do
    sign_in(member)
    get member_automation_numbers_path
    expect(response).to have_http_status(:redirect)
  end

  it "shows a row per project with its numbers, and a dash where there is nothing to divide" do
    finished(alpha)
    finished(alpha, approved_by: owner)
    sign_in(owner)
    get member_automation_numbers_path

    expect(response).to have_http_status(:ok)
    expect(row_names).to eq(%w[Alpha Beta])
    rows = doc.css("[data-test='automation-numbers-row']")
    expect(rows.first.at_css("[data-test='automation-numbers-completed']").text.strip).to eq("2")
    expect(rows.first.at_css("[data-test='automation-numbers-hands-off']").text.strip).to eq("50%")
    expect(rows.first.at_css("[data-test='automation-numbers-lead']").text.strip).to include("3")
    expect(rows.last.at_css("[data-test='automation-numbers-completed']").text.strip).to eq("0")
    expect(rows.last.at_css("[data-test='automation-numbers-hands-off']").text.strip).to eq("—")
  end

  it "sorts the rows by a number, the projects without it last" do
    finished(beta)
    sign_in(owner)
    get member_automation_numbers_path, params: { sort: "-hands_off" }

    expect(row_names).to eq(%w[Beta Alpha])
  end

  it "narrows the rows by project name and keeps the bar when nothing matches" do
    sign_in(owner)
    get member_automation_numbers_path, params: { q: "bet" }
    expect(row_names).to eq(%w[Beta])

    get member_automation_numbers_path, params: { q: "zzz" }
    expect(doc.at_css("[data-test='automation-numbers-no-match']")).to be_present
    expect(doc.at_css("[data-test='automation-numbers-toolbar']")).to be_present
  end

  it "renders in English too" do
    sign_in(owner)
    get member_automation_numbers_path, params: { locale: "en" }
    expect(response).to have_http_status(:ok)
  end

  def holds
    doc.css("[data-test='queue-hold']").to_h { |row| [ row["data-reason"], row.at_css("dd").text.strip.to_i ] }
  end

  it "counts each open allowed ticket once, respecting search, visibility and paused projects" do
    create(:account_permission, account: member, organization: org, permission_key: "agents.view", effect: :allow)
    create(:project_membership, project: alpha, account: member)
    paused = create(:project, organization: org, paused: true)
    allow_n_plus_one do
      [ alpha, alpha, beta, paused ].each { |project| create(:ticket, :agent_workable, organization: org, project:) }
      create(:ticket, :agent_blocked, organization: org, project: alpha)
      done = create(:ticket_status, organization: org, category: :done)
      create(:ticket, :agent_workable, organization: org, project: alpha, status: done)
    end
    sign_in(member)
    get member_automation_numbers_path
    expect(holds).to eq("no_machine" => 2)
    sign_in(owner)
    get member_automation_numbers_path
    expect(holds).to eq("no_machine" => 3)
    owner.update!(locale: "it")
    get member_automation_numbers_path, params: { q: "Beta" }
    expect(holds).to eq("no_machine" => 1)
    expect(doc.at_css("[data-test='queue-hold'] dt").text).to include(I18n.t("member.tickets.agent_eligibility.queue_hold.no_machine", locale: :it))
    get member_automation_numbers_path, params: { q: "Nothing matches" }
    expect(holds).to be_empty
  end

  it "uses queue filters on a served project and ignores a ticket ready to start" do
    create(:github_repository, project: alpha)
    account = Accounts::Service::Create.call(organization: org, name: "Host SA", project_ids: [ alpha.id ]).value
    create(:agent_host, organization: org, service_account: account)
    create(:ticket, :agent_workable, organization: org, project: alpha)
    create(:ticket, :agent_workable, organization: org, project: alpha, with_agent_workflow: true)
    sign_in(owner)
    get member_automation_numbers_path
    expect(holds).to eq("no_run" => 1)
  end
end
