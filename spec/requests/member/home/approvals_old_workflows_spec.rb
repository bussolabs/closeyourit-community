# frozen_string_literal: true

require "rails_helper"

# CYRA-1512 — a ticket keeps the workflow the machines left on it, and that row counts for nothing: a ticket in
# review is one decision of its reviewer, wherever the old run stopped. Rows go in by SQL, so nothing here
# needs an engine class: this file leaves together with the tables.
RSpec.describe "Approvals of tickets with an old workflow", type: :request do
  let(:organization) { create(:organization) }
  let(:project) { create(:project, organization:) }
  let(:reviewer) { create(:account) }
  let(:cto) { create(:account) }
  let(:in_review) { create(:ticket_status, :in_review, organization:) }
  let!(:resolved) { create(:ticket_status, :done, organization:) }
  let(:tickets) { old_runs.map { |columns| ticket_in_review(columns) } }
  let(:keys) { tickets.map { |ticket| "review:#{ticket.id}" } }

  before do
    create(:membership, account: reviewer, organization:, role: :owner)
    create(:membership, account: cto, organization:, role: :admin)
    create(:project_membership, account: cto, project:)
    organization.update_column(:cto_id, cto.id)
    allow_n_plus_one { tickets }
    # The run that stopped on its delivery was rejected once, then a person put the ticket back in review.
    Ticketing::Event.create!(organization:, ticket: tickets[7], actor: reviewer, actor_name: reviewer.name,
                             action: "review_rejected", data: {})
  end

  # One old run for each milestone it could stop at, in the order it reached them, then the two exits.
  def old_runs
    milestones = %i[triage_requested_at triage_started_at triaged_at planned_at approved_at autopilot_started_at
                    autopilot_completed_at candidate_verified_at autopilot_approved_at closer_staging_started_at
                    closer_staging_completed_at closer_staging_verified_at closer_production_started_at
                    closer_production_completed_at completed_at]
    reached = milestones.each_index.map { |last| milestones.first(last + 1).index_with { 1.month.ago } }
    delivered = milestones.first(8).index_with { 1.month.ago }
    reached + [ delivered.merge(blocked_at: 1.month.ago, blocked_phase: "autopilot", blocked_kind: "attempt_limit",
                                blocked_reason: "attempt_limit: autopilot failed 2 times"),
                delivered.merge(cancelled_at: 1.month.ago) ]
  end

  def ticket_in_review(columns)
    create(:ticket, organization:, project:, status: in_review, reviewer:).tap do |ticket|
      row = { id: SecureRandom.uuid, ticket_id: ticket.id, created_at: 2.months.ago, updated_at: 1.month.ago, **columns }
      connection = ApplicationRecord.connection
      connection.execute("INSERT INTO agents_workflows (#{row.keys.join(', ')}) " \
                         "VALUES (#{row.values.map { |value| connection.quote(value) }.join(', ')})")
    end
  end

  def sign_in(account)
    post login_path, params: { email: account.email, password: "Secret123!" }
  end

  def cli_headers(account)
    secret = Accounts::ApiTokens::Issue.call(account:, organization:, name: "CLI").value[:secret]
    { "Authorization" => "Bearer #{secret}" }
  end

  def html = Nokogiri::HTML(response.body)

  def statuses = Ticketing::Ticket.where(id: tickets.map(&:id)).distinct.pluck(:status_id)

  it "shows each one once to its reviewer, with the same number everywhere" do
    sign_in(reviewer)

    get member_home_approvals_path, params: { per: 50 }
    expect(html.css("[data-test='approvals-board-row']").map { |row| row["id"] })
      .to match_array(tickets.map { |ticket| "approvals-row-review-#{ticket.id}" })

    get member_home_approvals_count_path
    expect(html.text.strip).to eq(tickets.size.to_s)

    get root_path
    expect(html.at_css("[data-test='home-count-total']").text).to include(tickets.size.to_s)

    get "/cli/v1/approvals", headers: cli_headers(reviewer)
    expect(response.parsed_body["data"].map { |row| row["key"] }).to match_array(keys)

    get "/cli/v1/approvals/summary", headers: cli_headers(reviewer)
    expect(response.parsed_body["data"]).to include("awaiting" => tickets.size, "stalled" => 0)
  end

  it "asks nothing of the CTO, who is not the reviewer" do
    sign_in(cto)

    get member_home_approvals_path
    expect(html.css("[data-test='approvals-board-row']")).to be_empty

    get "/cli/v1/approvals", headers: cli_headers(cto)
    expect(response.parsed_body["data"]).to be_empty
  end

  it "approves them all together" do
    sign_in(reviewer)

    post member_home_approvals_bulk_path, params: { keys: }

    expect(flash[:notice]).to eq(I18n.t("member.approvals.bulk.done", count: tickets.size))
    expect(statuses).to eq([ resolved.id ])
  end

  it "approves each one from its row in the list" do
    sign_in(reviewer)

    allow_n_plus_one do
      keys.each do |key|
        post member_home_approvals_bulk_path, params: { keys: [ key ], from_row: "1" }, as: :turbo_stream
        expect(response).to have_http_status(:ok)
      end
    end

    expect(statuses).to eq([ resolved.id ])
  end

  it "approves each one from the home page, until nothing is left to decide" do
    sign_in(reviewer)

    allow_n_plus_one do
      tickets.size.times do
        get root_path
        form = html.at_css("[data-test='approvals-approve']").ancestors("form").first
        post form["action"], params: form.css("input[type='hidden']").to_h { |field| [ field["name"], field["value"] ] }
        expect(response).to redirect_to(root_path)
        expect(flash[:alert]).to be_nil
      end
      get root_path
    end

    expect(html.at_css("[data-test='home-empty-done']")).to be_present
    expect(statuses).to eq([ resolved.id ])
  end
end
