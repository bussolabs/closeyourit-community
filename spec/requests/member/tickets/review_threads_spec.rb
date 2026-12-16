# frozen_string_literal: true

require "rails_helper"

# CYRA-1136 — the open GitHub review threads in the ticket page, and sending the ticked ones to the agent.
RSpec.describe "Member::Tickets::ReviewThreads", type: :request do
  let(:org) { create(:organization) }
  let(:admin) { create(:account) }
  let(:member) { create(:account) }
  let(:project) { create(:project, organization: org) }
  let(:in_review) { create(:ticket_status, :in_review, organization: org, position: 2) }
  let!(:in_progress) { create(:ticket_status, :in_progress, organization: org, position: 1) }
  let(:ticket) { create(:ticket, organization: org, project:, status: in_review, with_agent_workflow: true) }
  let(:repository) { create(:github_repository, project:, full_name: "bussolabs/app") }
  let(:pull_request) { create(:github_pull_request, repository:, ticket:, number: 42) }
  let(:threads) do
    [
      { id: "T1", path: "app/a.rb", line: 3, resolved: false, outdated: false, author: "alice", body: "Rename this", url: "https://github.com/t1" },
      { id: "T2", path: "app/b.rb", line: 9, resolved: false, outdated: true, author: "bob", body: "Add a test", url: "https://github.com/t2" },
      { id: "T3", path: "app/c.rb", line: 1, resolved: false, outdated: false, author: "carol", body: "Later", url: "https://github.com/t3" }
    ]
  end

  before do
    create(:membership, account: admin, organization: org, role: :owner)
    create(:membership, account: member, organization: org, role: :member)
    create(:project_membership, account: member, project:)
    now = Time.current
    ticket.agent_workflow.update!(triage_started_at: now, triaged_at: now, planned_at: now, approved_at: now,
                                  autopilot_started_at: now, autopilot_completed_at: now)
  end

  def sign_in(account)
    post login_path, params: { email: account.email, password: "Secret123!" }
  end

  def stub_reading(result)
    allow(Ticketing::Github::ReviewThreads).to receive(:call).and_return(result)
  end

  def reading = Result.ok(Ticketing::Github::ReviewThreads::Reading.new(pull_request:, threads:))

  it "keeps code discussions private even for a customer allowed to edit tickets" do
    customer = create(:account)
    create(:membership, organization: org, account: customer, role: :customer)
    create(:project_membership, project:, account: customer)
    create(:account_permission, organization: org, account: customer, permission_key: "tickets.edit")
    ticket.update!(reporter: customer)
    sign_in(customer)
    expect(Ticketing::Github::ReviewThreads).not_to receive(:call)

    get member_ticket_review_threads_path(ticket)
    expect(response).to have_http_status(:not_found)
    post member_ticket_automation_review_comments_path(ticket), params: { thread_ids: %w[T1] }
    expect(response).to have_http_status(:not_found)
  end

  describe "GET /member/tickets/:ticket_id/threads" do
    it "lists the open threads with file, line and author, and the send button" do
      stub_reading(reading)
      sign_in(admin)

      get member_ticket_review_threads_path(ticket)

      expect(response).to have_http_status(:ok)
      expect(response.body).to include("app/a.rb:3", "alice", "app/b.rb:9", "bob", "Rename this")
      expect(response.body).to include(I18n.t("member.tickets.github.review_threads.outdated"))
      expect(response.body).to include('data-test="review-threads-send"')
      expect(response.body.scan('data-test="review-thread-checkbox"').size).to eq(3)
    end

    it "shows the threads but no button to who cannot reject the review" do
      stub_reading(reading)
      sign_in(member)

      get member_ticket_review_threads_path(ticket)

      expect(response.body).to include("app/a.rb:3")
      expect(response.body).not_to include('data-test="review-threads-send"')
      expect(response.body).not_to include('data-test="review-thread-checkbox"')
    end

    it "says there is nothing to send when no thread is open" do
      stub_reading(Result.ok(Ticketing::Github::ReviewThreads::Reading.new(pull_request:, threads: [])))
      sign_in(admin)

      get member_ticket_review_threads_path(ticket)

      expect(response.body).to include(I18n.t("member.tickets.github.review_threads.empty"))
      expect(response.body).not_to include('data-test="review-threads-send"')
    end

    it "says GitHub cannot be read, without failing the request" do
      stub_reading(Result.err(AppError.new("down", code: "R502-GITHUB-013")))
      sign_in(admin)

      get member_ticket_review_threads_path(ticket)

      expect(response).to have_http_status(:ok)
      expect(response.body).to include(I18n.t("member.tickets.github.review_threads.unreachable"))
    end

    it "is not found on a ticket the reader does not see" do
      sign_in(admin)
      foreign = create(:ticket, organization: create(:organization))

      get member_ticket_review_threads_path(foreign)

      expect(response).to have_http_status(:not_found)
    end
  end

  describe "the ticket page" do
    it "loads the threads in a lazy frame when the ticket has an open pull request" do
      pull_request
      sign_in(admin)

      get member_ticket_path(ticket)

      expect(response.body).to include(member_ticket_review_threads_path(ticket))
    end
  end

  describe "POST /member/tickets/:ticket_id/automation/comments" do
    it "sends the ticked threads and queues the agent again" do
      stub_reading(reading)
      sign_in(admin)

      post member_ticket_automation_review_comments_path(ticket), params: { thread_ids: %w[T1 T2] }

      expect(response).to redirect_to(member_ticket_path(ticket, tab: "automation"))
      expect(flash[:notice]).to eq(I18n.t("member.tickets.github.review_threads.sent"))
      expect(ticket.agent_workflow.review_comments.pluck(:thread_id)).to match_array(%w[T1 T2])
      expect(ticket.reload.status).to eq(in_progress)
    end

    it "refuses a forced send from who cannot reject the review" do
      stub_reading(reading)
      sign_in(member)

      post member_ticket_automation_review_comments_path(ticket), params: { thread_ids: %w[T1] }

      expect(response).to redirect_to(root_path)
      expect(ticket.agent_workflow.review_comments).to be_empty
      expect(ticket.reload.status).to eq(in_review)
    end
  end
end
