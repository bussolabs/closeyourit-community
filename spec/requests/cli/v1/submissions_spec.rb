# frozen_string_literal: true

require "rails_helper"

RSpec.describe "CLI offline submissions", type: :request do
  let(:account) { create(:account) }
  let(:organization) { create(:organization) }
  let(:project) { create(:project, organization:) }
  let(:ticket) { create(:ticket, project:, organization:) }
  let(:uuid) { SecureRandom.uuid }
  let(:payload) { { project_key: project.key, title: "Offline report", description: "Details" } }
  let(:comment) { { ticket: ticket.code, body: "Offline comment" } }

  before do
    create(:membership, account:, organization:, role: :owner)
    create(:ticket_status, organization:, category: :open)
    create(:ticket_priority, organization:)
  end

  def auth(actor = account)
    issued = Accounts::ApiTokens::Issue.call(account: actor, organization:, name: "Mobile")
    { "Authorization" => "Bearer #{issued.value[:secret]}" }
  end

  def submit(data, type: "tickets", key: uuid, actor: account)
    put "/cli/v1/submissions/#{type}/#{key}", headers: auth(actor), params: data, as: :json
    response.parsed_body
  end

  it "advertises safe retries to authenticated clients" do
    get "/cli/v1/whoami", headers: auth
    expect(response.parsed_body.dig("data", "capabilities")).to include("outbox.idempotent_submissions")
    put "/cli/v1/submissions/tickets/#{uuid}", params: payload, as: :json
    expect(response).to have_http_status(:unauthorized)
  end

  it "replays the original ticket receipt across tokens and JSON key order" do
    expect do
      first = submit(payload)
      expect(response).to have_http_status(:created)
      expect(first.dig("data", "id")).to eq(project.tickets.sole.id)
      expect(submit(payload.to_a.reverse.to_h)).to eq(first)
    end.to change(Ticketing::Ticket, :count).by(1)
  end

  it "rejects changed text and reuse across operations" do
    submit(payload)
    expect(submit(payload.merge(title: "Changed")).dig("error", "code")).to eq("R409-SUBMISSION-001")
    expect(response).to have_http_status(:conflict)
    expect(submit(comment, type: "comments").dig("error", "code")).to eq("R409-SUBMISSION-001")
    expect(ticket.comments).to be_empty
  end

  it "checks project visibility again before replaying a comment" do
    member = create(:account)
    create(:membership, account: member, organization:, role: :member)
    link = create(:project_membership, account: member, project:)
    first = submit(comment, type: "comments", actor: member)
    expect(first.dig("data", "id")).to eq(ticket.comments.sole.id)
    expect(submit(comment, type: "comments", actor: member)).to eq(first)
    link.destroy!
    expect(submit(comment, type: "comments", actor: member).dig("error", "code")).to eq("R404-SUBMISSION-001")
    expect(submit(comment, type: "comments")).not_to eq(first)
    expect(ticket.comments.reload.size).to eq(2)
  end

  it "never reserves a key on a validation error" do
    expect(submit(payload, key: "invalid").dig("error", "code")).to eq("R422-SUBMISSION-001")
    expect(submit(payload.merge(title: " ")).dig("error", "code")).to eq("R422-SUBMISSION-001")
    expect(submit(comment.merge(body: ""), type: "comments").dig("error", "code")).to eq("R422-SUBMISSION-001")
    expect(submit(payload).dig("data", "id")).to be_present
  end

  it "hides resources in other organizations" do
    outside = create(:project)
    expect(submit(payload.merge(project_key: outside.key)).dig("error", "code")).to eq("R404-SUBMISSION-001")
  end
end
