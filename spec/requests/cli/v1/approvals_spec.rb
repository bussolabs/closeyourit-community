# frozen_string_literal: true

require "rails_helper"

# CYRA-1184 — the approvals queue from the terminal (`cyi approvals`): same queue, same card, same
# decisions as the web page, through the same services.
RSpec.describe "Cli::V1::Approvals", type: :request do
  let(:organization) { create(:organization) }
  let(:owner) { create(:account) }
  let(:project) { create(:project, organization:) }
  let(:headers) { { "Authorization" => "Bearer #{token_for(owner)}" } }

  before { create(:membership, account: owner, organization:, role: :owner) }

  def token_for(account)
    Accounts::ApiTokens::Issue.call(account:, organization:, name: "CLI").value[:secret]
  end

  def review_ticket(**attributes)
    create(:ticket, organization:, project:, reviewer: owner, title: "Check the delivery",
                    status: create(:ticket_status, :in_review, organization:), **attributes)
  end

  def secret_request(**attributes)
    create(:secret_change_request, project:, organization:, requested_by: create(:account), **attributes)
  end

  def ask_on!(ticket)
    comment = ticket.comments.create!(body: "Please clarify", author: owner)
    Ticketing::Event.create!(organization:, ticket:, actor: owner, actor_name: owner.name,
                             action: Home::Approvals::Decide::ASK_ACTION, data: { "comment_id" => comment.id })
  end

  def data = response.parsed_body["data"]
  def meta = response.parsed_body["meta"]

  it "refuses a call without a bearer token" do
    get "/cli/v1/approvals"

    expect(response).to have_http_status(:unauthorized)
  end

  describe "GET index" do
    it "lists the queue with key, state, code and counts" do
      ticket = review_ticket
      request = secret_request

      get "/cli/v1/approvals", headers: headers

      expect(response).to have_http_status(:ok)
      expect(data.map { |row| row["key"] }).to contain_exactly("review:#{ticket.id}", "secret_change:#{request.id}")
      row = data.find { |item| item["key"] == "review:#{ticket.id}" }
      expect(row).to include("kind" => "review", "state" => "review", "code" => ticket.code,
                             "subtitle" => "Check the delivery", "deferred_until" => nil, "bulk_approvable" => true,
                             "path" => "/member/home/approvals/review/#{ticket.id}")
      expect(row["project"]).to eq("key" => project.key, "name" => project.name)
      expect(meta).to include("total" => 2, "totals" => { "review" => 1, "secret_change" => 1 })
    end

    it "filters by state" do
      secret_request
      ticket = review_ticket

      get "/cli/v1/approvals", params: { state: "review" }, headers: headers

      expect(data.map { |row| row["key"] }).to eq([ "review:#{ticket.id}" ])
    end

    # A script that asked for plans must not receive the reviews instead, and approve them. CYRA-1512
    %w[awaiting_approval awaiting_autopilot_approval review_blocked clarification].each do |state|
      it "has no row for #{state}, a state only the machines had" do
        review_ticket

        get "/cli/v1/approvals", params: { state: }, headers: headers

        expect(response).to have_http_status(:ok)
        expect(data).to eq([])
        expect(meta).to include("totals" => { "review" => 1 }, "deferred_count" => 0)
      end
    end

    it "has no row for the work of one machine" do
      review_ticket

      get "/cli/v1/approvals", params: { agent_id: SecureRandom.uuid }, headers: headers

      expect(data).to eq([])
    end

    it "takes any other unknown state as no filter, as the page does" do
      ticket = review_ticket

      get "/cli/v1/approvals", params: { state: "made-up" }, headers: headers

      expect(data.map { |row| row["key"] }).to eq([ "review:#{ticket.id}" ])
    end

    it "marks the rows deferred to tomorrow" do
      ticket = review_ticket
      Home::Deferrals::Defer.call(account: owner, organization:, card_key: "review:#{ticket.id}")

      get "/cli/v1/approvals", headers: headers

      expect(data.first["deferred_until"]).to be_present
    end
  end

  describe "GET show" do
    it "returns the review with its report and the decisions allowed" do
      ticket = review_ticket
      create(:ticket_report, ticket:, organization:, body: "Fixed the invoice total.")

      get "/cli/v1/approvals/review/#{ticket.id}", headers: headers

      expect(response).to have_http_status(:ok)
      expect(data).to include("key" => "review:#{ticket.id}", "kind" => "review",
                              "decisions" => %w[approve reject ask],
                              "path" => "/member/home/approvals/review/#{ticket.id}")
      expect(data["ticket"]).to include("code" => ticket.code, "title" => "Check the delivery")
      expect(data["report"]).to include("body" => "Fixed the invoice total.")
      expect(data["secret_change"]).to be_nil
    end

    it "returns what a secret change asks for, never its value" do
      request = secret_request(name: "STRIPE_KEY", reason: "Rotated today")

      get "/cli/v1/approvals/secret_change/#{request.id}", headers: headers

      expect(data).to include("kind" => "secret_change", "decisions" => %w[approve reject], "ticket" => nil)
      expect(data["secret_change"].keys)
        .to contain_exactly("action", "name", "environment", "project", "requested_by", "reason")
      expect(data["secret_change"]).to include("name" => "STRIPE_KEY", "reason" => "Rotated today")
    end

    it "answers 404 for a card of another organization" do
      other = create(:organization)
      foreign = create(:ticket, organization: other, project: create(:project, organization: other))

      get "/cli/v1/approvals/review/#{foreign.id}", headers: headers

      expect(response).to have_http_status(:not_found)
    end

    %w[agent_plan clarification].each do |kind|
      it "answers 404 for a card of the kind #{kind}, which is gone" do
        get "/cli/v1/approvals/#{kind}/#{SecureRandom.uuid}", headers: headers

        expect(response).to have_http_status(:not_found)
      end
    end
  end

  describe "POST decision" do
    it "approves a review" do
      create(:ticket_status, :done, organization:)
      ticket = review_ticket

      post "/cli/v1/approvals/review/#{ticket.id}/decision", params: { decision: "approve" }, headers: headers

      expect(response).to have_http_status(:ok)
      expect(data).to eq("key" => "review:#{ticket.id}", "decision" => "approve")
      expect(ticket.reload.status.category).to eq("done")
    end

    it "refuses a rejection without a reason" do
      ticket = review_ticket

      post "/cli/v1/approvals/review/#{ticket.id}/decision", params: { decision: "reject" }, headers: headers

      expect(response).to have_http_status(:unprocessable_content)
      expect(response.parsed_body.dig("error", "code")).to eq("R422-APPROVAL-002")
      expect(ticket.reload.status.review_gate?).to be(true)
    end

    # The installed CLI and the phone still send the two fields that chose how a machine started again.
    it "sends the work back with a reason, whatever the fields of the machines say" do
      in_progress = create(:ticket_status, :in_progress, organization:)
      ticket = review_ticket

      post "/cli/v1/approvals/review/#{ticket.id}/decision",
           params: { decision: "reject", text: "Split it in two", reject_mode: "rework", delivery_key: "old" },
           headers: headers

      expect(response).to have_http_status(:ok)
      expect(ticket.reload.status).to eq(in_progress)
    end

    it "asks for details and leaves the review undecided" do
      ticket = review_ticket

      post "/cli/v1/approvals/review/#{ticket.id}/decision",
           params: { decision: "ask", text: "Which browser?" }, headers: headers

      expect(response).to have_http_status(:ok)
      expect(ticket.comments.pluck(:body)).to eq([ "Which browser?" ])
      expect(ticket.reload.status.review_gate?).to be(true)
    end

    %w[reply retry reassess].each do |decision|
      it "refuses #{decision}, a decision only a machine's card had" do
        ticket = review_ticket

        post "/cli/v1/approvals/review/#{ticket.id}/decision", params: { decision:, text: "x" }, headers: headers

        expect(response).to have_http_status(:unprocessable_content)
        expect(ticket.reload.status.review_gate?).to be(true)
      end
    end

    it "answers 404 for a card of another organization" do
      other = create(:organization)
      foreign = create(:ticket, organization: other, project: create(:project, organization: other))

      post "/cli/v1/approvals/review/#{foreign.id}/decision", params: { decision: "approve" }, headers: headers

      expect(response).to have_http_status(:not_found)
    end
  end

  describe "POST deferral" do
    it "defers the card to tomorrow morning without deciding it" do
      ticket = review_ticket

      post "/cli/v1/approvals/review/#{ticket.id}/deferral", headers: headers

      expect(response).to have_http_status(:ok)
      expect(data["until_at"]).to be_present
      expect(Home::Deferral.live_keys_for(owner, organization:)).to include("review:#{ticket.id}")
      expect(ticket.reload.status.review_gate?).to be(true)
    end

    it "answers 404 for a card that is not mine" do
      post "/cli/v1/approvals/review/#{SecureRandom.uuid}/deferral", headers: headers

      expect(response).to have_http_status(:not_found)
      expect(Home::Deferral.count).to eq(0)
    end
  end

  it "CYRA-1426 hides paused work unless explicitly requested" do
    ticket = review_ticket(title: "Deferred rollout")
    post "/cli/v1/approvals/review/#{ticket.id}/deferral", headers: headers
    expect(response).to have_http_status(:ok)
    project.update!(paused: true)
    get "/cli/v1/approvals", headers: headers
    expect(response.body).not_to include("Deferred rollout")
    expect(meta).to include("total" => 0, "deferred_count" => 0)
    get "/cli/v1/approvals", headers:, params: { include_paused: "1" }
    expect(response.body).to include("Deferred rollout")
    expect(meta).to include("total" => 1, "deferred_count" => 1)
  end

  # The phone's home screen widget refuses the whole answer when a key is missing, `stalled` is not a number, or
  # `awaiting` is below it. CYRA-1512
  describe "GET /cli/v1/approvals/summary" do
    def approved(at:, project: self.project, action: "review_approved")
      ticket = create(:ticket, project:, organization:)
      Ticketing::Event.create!(organization:, ticket:, actor: owner, actor_name: owner.name, action:, created_at: at)
      ticket
    end

    it "requires a valid device session" do
      get "/cli/v1/approvals/summary"
      expect(response).to have_http_status(:unauthorized)
    end

    it "has the four keys the widget reads and no other, with nothing to report" do
      get "/cli/v1/approvals/summary", headers: headers
      expect(response).to have_http_status(:ok)
      expect(data.keys).to contain_exactly("awaiting", "stalled", "last_finished", "generated_at")
      expect(data).to include("awaiting" => 0, "stalled" => 0, "last_finished" => nil)
      expect(Time.iso8601(data.fetch("generated_at"))).to be_within(2.seconds).of(Time.current)
    end

    it "counts the decisions, and none is ever stopped" do
      review_ticket
      secret_request
      get "/cli/v1/approvals/summary", headers: headers
      expect(data.keys).to contain_exactly("awaiting", "stalled", "last_finished", "generated_at")
      expect(data).to include("awaiting" => 2, "stalled" => 0)
    end

    it "excludes a decision waiting for someone else to answer" do
      ask_on!(review_ticket)

      get "/cli/v1/approvals/summary", headers: headers
      expect(data).to include("awaiting" => 0, "stalled" => 0)
    end

    it "only reports the last approved review from a visible active project" do
      member = create(:account)
      create(:membership, account: member, organization:, role: :member)
      create(:project_membership, account: member, project:)
      at = 1.hour.ago
      approved(at: 2.hours.ago)
      ticket = approved(at:)
      approved(at: 15.minutes.ago, action: "review_rejected")
      approved(at: 10.minutes.ago, project: create(:project, organization:))
      paused = create(:project, organization:, paused: true)
      create(:project_membership, account: member, project: paused)
      approved(at: 5.minutes.ago, project: paused)

      get "/cli/v1/approvals/summary", headers: { "Authorization" => "Bearer #{token_for(member)}" }
      expect(data.fetch("last_finished")).to eq(
        "ticket" => { "id" => ticket.id, "code" => ticket.code, "title" => ticket.title },
        "finished_at" => at.utc.iso8601
      )
    end
  end
end
