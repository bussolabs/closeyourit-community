# frozen_string_literal: true

require "rails_helper"

# CYRA-1474 — whoever sends a request stays on its page and answers the machine's questions there.
RSpec.describe "Member ticket intake", type: :request do
  let(:organization) { create(:organization) }
  let(:project) { create(:project, organization:, auto_go_ahead_enabled: true) }
  let(:author) { member }
  let(:ticket) { create(:ticket, organization:, project:, origin: "form", reporter: author, created_by: author) }

  def member
    create(:account).tap do |account|
      create(:membership, account:, organization:, role: :member)
      create(:project_membership, account:, project:)
    end
  end

  def log_in(account) = post(login_path, params: { email: account.email, password: "Secret123!" })

  def html = Nokogiri::HTML(response.body)

  def panel(state) = html.at_css("[data-test='ticket-intake-#{state}']")

  def ask(**attributes)
    create(:ticket_question, ticket:, author: member, origin: :agent, blocking: true, body: "Which amount?",
                                options: [ { "label" => "Net", "recommended" => true }, { "label" => "Gross" } ], **attributes)
  end

  before do
    create(:github_repository, project:)
    log_in(author)
  end

  it "says the request is being checked and keeps itself up to date" do
    get member_ticket_path(ticket)

    expect(panel("checking")).to be_present
    expect(panel("checking")["data-live-frame-url-value"]).to eq(member_ticket_intake_path(ticket))
  end

  it "shows the questions with the proposed answers and comes back here after one" do
    question = ask

    get member_ticket_path(ticket)
    expect(panel("questions").text).to include("Which amount?", "Net", "Gross")
    expect(html.at_css("[data-test='ticket-blocked-by-questions']")).to be_nil

    post member_ticket_question_answers_path(ticket, question), params: { choice: 1, return_tab: "detail" }
    expect(response).to redirect_to(member_ticket_path(ticket))
    follow_redirect!
    expect(panel("questions")).to be_nil
  end

  it "does not reload under a person who is typing an answer" do
    ask
    get member_ticket_intake_path(ticket)

    expect(response).to have_http_status(:ok)
    expect(panel("questions")).to be_present
    expect(html.css("[data-controller~='live-frame']")).to be_empty
  end

  it "says nothing was missing when the check ends without questions" do
    ticket.create_agent_workflow!(triage_requested_at: 2.minutes.ago, triaged_at: Time.current)
    get member_ticket_path(ticket)

    expect(panel("clear")).to be_present
  end

  it "stays silent for another person, an old request or a project that waits for a person" do
    ticket.update!(created_at: 2.hours.ago)
    get member_ticket_path(ticket)
    expect(panel("checking")).to be_nil

    ticket.update!(created_at: Time.current)
    project.update!(auto_go_ahead_enabled: false)
    get member_ticket_path(ticket)
    expect(panel("checking")).to be_nil

    project.update!(auto_go_ahead_enabled: true)
    log_in(member)
    get member_ticket_path(ticket)
    expect(panel("checking")).to be_nil
  end

  it "stays silent when a person decides whether machines may work on it" do
    ticket.update!(agent_eligibility: :blocked)
    get member_ticket_path(ticket)

    expect(panel("checking")).to be_nil
  end

  it "hides a ticket the person cannot see" do
    get member_ticket_intake_path(create(:ticket, project: create(:project, organization:)))
    expect(response).to have_http_status(:not_found)

    get member_ticket_intake_path(create(:ticket, project: create(:project)))

    expect(response).to have_http_status(:not_found)
  end

  it "tells the open page when a recent request moves, and only then" do
    signal = [ Realtime::Streams.ticket(ticket), { action: :refresh_frame, target: Ticketing::Intake.frame_id(ticket), render: false } ]
    allow(Turbo::StreamsChannel).to receive(:broadcast_action_to).and_call_original
    Ticketing::RecordActivity.call(ticket:, action: "question_asked")
    expect(Turbo::StreamsChannel).to have_received(:broadcast_action_to).with(signal.first, **signal.last).once

    ticket.update!(created_at: 2.hours.ago)
    Ticketing::RecordActivity.call(ticket:, action: "question_asked")
    expect(Turbo::StreamsChannel).to have_received(:broadcast_action_to).with(signal.first, **signal.last).once
  end
end
