# frozen_string_literal: true

require "rails_helper"

# The morning summary page: the stored days, newest first, each read on the tickets the viewer decides on.
RSpec.describe "Member::AutomationSummaries", type: :request do
  let(:org) { create(:organization) }
  let(:alice) { create(:account) }
  let(:bruno) { create(:account) }
  let(:member) { create(:account) }
  let!(:alpha) { create(:project, organization: org, name: "Alpha") }
  let!(:beta) { create(:project, organization: org, name: "Beta") }
  let(:yesterday) { Date.new(2026, 11, 29) }
  let(:noon) { Time.zone.local(2026, 11, 29, 12) }

  around { |example| travel_to(Time.zone.local(2026, 11, 30, 9)) { example.run } }

  before do
    create(:membership, account: alice, organization: org, role: :owner)
    create(:membership, account: bruno, organization: org, role: :admin)
    create(:membership, account: member, organization: org, role: :member)
    create(:account_permission, account: bruno, organization: org, permission_key: "agents.view", effect: :allow)
    create(:project_membership, project: beta, account: bruno)
    alpha.update_column(:cto_id, alice.id)
    beta.update_column(:cto_id, bruno.id)
  end

  def sign_in(account)
    post login_path, params: { email: account.email, password: "Secret123!" }
  end

  def doc = Nokogiri::HTML(response.body)

  def flow(project, **attributes)
    ticket = create(:ticket, organization: org, project:, with_agent_workflow: true)
    ticket.agent_workflow.tap { |workflow| workflow.update!(created_at: noon - 3.days, **attributes) }
  end

  def released(project, **attributes) = flow(project, completed_at: noon, **attributes)

  def stopped(project, reason)
    flow(project, planned_at: noon - 1.day, blocked_at: noon, blocked_phase: "autopilot",
                  blocked_kind: "agent_blocked", blocked_reason: reason)
  end

  def auto_event(workflow, action)
    create(:ticket_event, ticket: workflow.ticket, action:, actor: nil, actor_name: "System", data: {}, created_at: noon)
  end

  # Setup, not the request: the morning run reads each recent day on its own, a few queries per day by design.
  def write = allow_n_plus_one { Agents::DailySummaryJob.perform_now }

  def summaries = doc.css("[data-test='automation-summary']")
  def section(test) = doc.css("[data-test='#{test}'] [data-test='automation-summary-line']")
  def tickets(test) = section(test).map { |line| line.at_css("[data-test='automation-summary-ticket']").text.strip }
  def hands_off = doc.at_css("[data-test='automation-summary-hands-off']").text.squish

  it "sends an anonymous visitor to the login" do
    get member_automation_summaries_path
    expect(response).to redirect_to(login_path)
  end

  it "keeps out a member without the agents permission" do
    sign_in(member)
    get member_automation_summaries_path
    expect(response).to have_http_status(:redirect)
  end

  it "opens for who decides and turns away who sees the agents but decides on no project" do
    sign_in(alice)
    get member_automation_summaries_path
    expect(response).to have_http_status(:ok)

    alpha.update_column(:cto_id, bruno.id)
    get member_automation_summaries_path
    expect(response).to redirect_to(member_automation_numbers_path)
  end

  it "distinguishes confirmed deployments from other completed work in stored summaries" do
    verified = released(alpha, **Agents::Workflows::ReleaseWatch.open_attributes(noon))
    other = released(alpha)
    write
    sign_in(alice)
    get member_automation_summaries_path
    expect(tickets("automation-summary-verified")).to eq([ verified.ticket.code ])
    expect(tickets("automation-summary-released")).to eq([ other.ticket.code ])
  end

  it "shows the tickets that reached production alone, each opening its ticket, and the count on top" do
    shipped = allow_n_plus_one { Array.new(3) { released(alpha) } }
    released(alpha, closer_production_approved_by: alice)
    write
    sign_in(alice)
    get member_automation_summaries_path

    expect(response).to have_http_status(:ok)
    expect(summaries.size).to eq(1)
    links = section("automation-summary-released").map { |line| line.at_css("a")["href"] }
    expect(links).to include(*shipped.map { |workflow| member_ticket_path(workflow.ticket) })
    expect(hands_off).to include("3 of 4")
  end

  it "reads 2 of 3 when one of the three had a person" do
    allow_n_plus_one { 2.times { released(alpha) } }
    released(alpha, approved_by: alice)
    write
    sign_in(alice)
    get member_automation_summaries_path

    expect(hands_off).to start_with("2 of 3")
  end

  it "lists the plans and deliveries passed alone with their ticket" do
    plan = flow(alpha)
    delivery = flow(alpha)
    auto_event(plan, "plan_supporter_approved")
    auto_event(delivery, "autopilot_auto_approved")
    write
    sign_in(alice)
    get member_automation_summaries_path

    expect(tickets("automation-summary-automatic")).to contain_exactly(plan.ticket.code, delivery.ticket.code)
  end

  it "lists the stopped work apart, each with its reason" do
    stopped(alpha, "The repository is not linked")
    stopped(alpha, "The tests stay red")
    write
    sign_in(alice)
    get member_automation_summaries_path

    reasons = section("automation-summary-blocked").map { |line| line.at_css("[data-test='automation-summary-reason']").text }
    expect(reasons).to contain_exactly("The repository is not linked", "The tests stay red")
    expect(section("automation-summary-released")).to be_empty
  end

  it "shows nothing new after an empty day" do
    flow(alpha)
    write
    sign_in(alice)
    get member_automation_summaries_path

    expect(summaries).to be_empty
    expect(doc.at_css("[data-test='automation-summaries-empty']")).to be_present
  end

  it "shows each person only the tickets of the projects they decide on, and counts those alone" do
    mine = released(alpha)
    theirs = released(beta, approved_by: bruno)
    write

    sign_in(alice)
    get member_automation_summaries_path
    expect(tickets("automation-summary-released")).to eq([ mine.ticket.code ])
    expect(hands_off).to start_with("1 of 1")

    reset!
    sign_in(bruno)
    get member_automation_summaries_path
    expect(response).to have_http_status(:ok)
    expect(tickets("automation-summary-released")).to eq([ theirs.ticket.code ])
    expect(hands_off).to start_with("0 of 1")
  end

  it "drops a day that has nothing for the viewer" do
    released(beta)
    write
    sign_in(alice)
    get member_automation_summaries_path

    expect(summaries).to be_empty
  end

  # Two memberships and no stored choice: the open organization is chosen explicitly, never left to the database order.
  it "never shows another organization's summary" do
    other = create(:organization)
    create(:membership, account: alice, organization: other, role: :owner)
    elsewhere = create(:project, organization: other)
    elsewhere.update_column(:cto_id, alice.id)
    shipped = create(:ticket, organization: other, project: elsewhere, with_agent_workflow: true).agent_workflow
    shipped.update!(created_at: noon - 3.days, completed_at: noon)
    write
    expect(Agents::DailySummary.where(organization: other).count).to eq(1)
    sign_in(alice)
    post member_organization_switches_path, params: { organization_id: org.id }
    get member_automation_summaries_path

    expect(summaries).to be_empty

    post member_organization_switches_path, params: { organization_id: other.id }
    get member_automation_summaries_path

    expect(summaries.size).to eq(1)
    expect(tickets("automation-summary-released")).to eq([ shipped.ticket.code ])
  end

  it "puts the newest day on top" do
    released(alpha)
    flow(alpha, completed_at: noon - 1.day)
    write
    sign_in(alice)
    get member_automation_summaries_path

    expect(summaries.map { |node| node["data-day"] }).to eq(%w[2026-11-29 2026-11-28])
  end

  it "renders in Italian too" do
    released(alpha)
    write
    alice.update!(locale: "it")
    sign_in(alice)
    get member_automation_summaries_path
    expect(response).to have_http_status(:ok)
    expect(hands_off).to start_with("1 su 1")
  end
end
