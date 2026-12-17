# frozen_string_literal: true

require "rails_helper"

# CYRA-1140 — search the saved conversations of past attempts.
RSpec.describe "Member::AutomationConversations", type: :request do
  let(:org) { create(:organization) }
  let(:owner) { create(:account) }
  let(:project) { create(:project, organization: org) }

  before { create(:membership, account: owner, organization: org, role: :owner) }

  def sign_in(account)
    post login_path, params: { email: account.email, password: "Secret123!" }
  end

  def conversation(project, text)
    ticket = create(:ticket, organization: org, project:, with_agent_workflow: true)
    attempt = create(:agent_attempt, workflow: ticket.agent_workflow, organization: org)
    Agents::AttemptConversation.create!(attempt:, messages: [ { role: "user", text: "Start" }, { role: "tool", text: } ])
  end

  def doc = Nokogiri::HTML(response.body)

  it "lists the attempts that met an error, with ticket and date, and opens the ticket at the match" do
    first = conversation(project, "raised LeaseExpired at claim")
    conversation(project, "LeaseExpired again")
    conversation(project, "All green")
    sign_in(owner)

    get member_automation_conversations_path, params: { q: "LeaseExpired" }

    expect(response).to have_http_status(:ok)
    expect(doc.css("[data-test='automation-conversation-hit']").size).to eq(2)
    ticket = first.attempt.workflow.ticket
    expect(doc.css("[data-test='automation-conversation-ticket']").map(&:text).join).to include(ticket.code)
    href = doc.css("[data-test='automation-conversation-open']").map { |link| link["href"] }
              .find { |link| link.include?(first.attempt_id) }
    expect(href).to eq(member_ticket_path(ticket, tab: "automation", conversation: first.attempt_id, anchor: "conversation-message-1"))

    get href
    expect(Nokogiri::HTML(response.body).at_css("#conversation-message-1").text).to include("raised LeaseExpired at claim")
  end

  it "asks for a query before searching" do
    sign_in(owner)
    get member_automation_conversations_path
    expect(doc.at_css("[data-test='automation-conversations-start']")).to be_present
  end

  it "leaves out the projects the member cannot see" do
    member = create(:account)
    create(:membership, account: member, organization: org, role: :member)
    create(:account_permission, account: member, organization: org, permission_key: "agents.view", effect: :allow)
    create(:project_membership, project:, account: member)
    conversation(project, "LeaseExpired visible")
    conversation(create(:project, organization: org), "LeaseExpired hidden")
    sign_in(member)

    get member_automation_conversations_path, params: { q: "LeaseExpired" }

    expect(doc.css("[data-test='automation-conversation-snippet']").map(&:text)).to eq([ "LeaseExpired visible" ])
  end

  it "keeps customers out" do
    customer = create(:account)
    create(:membership, account: customer, organization: org, role: :customer)
    create(:account_permission, account: customer, organization: org, permission_key: "agents.view", effect: :allow)
    create(:project_membership, project:, account: customer)
    conversation(project, "LeaseExpired internal")
    sign_in(customer)

    get member_automation_conversations_path, params: { q: "LeaseExpired" }

    expect(response).to have_http_status(:redirect)
    expect(response.body).not_to include("LeaseExpired internal")
  end
end
