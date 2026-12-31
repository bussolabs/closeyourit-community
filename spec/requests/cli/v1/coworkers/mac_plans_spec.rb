# frozen_string_literal: true

require "rails_helper"
require_relative "../../../../services/coworkers/plans/examples"

RSpec.describe "Mac plan API", type: :request do
  include_context "local plan operator"

  let(:credentials) { { expected_account_id: account.id, expected_organization_id: organization.id, device_token: secret } }
  let(:auth) do
    token = Accounts::ApiTokens::Issue.call(account:, organization:, name: "Mac plan").value.fetch(:secret)
    { "Authorization" => "Bearer #{token}" }
  end

  before { host! "127.0.0.1" }

  def api(status, path: "", **fields)
    Prosopite.finish
    Prosopite.scan
    post "/cli/v1/coworkers/macs/#{device.id}/plans#{path}", params: credentials.merge(fields), headers: auth, as: :json
    expect(response).to have_http_status(status)
    response.parsed_body
  end

  it "shares exact branch versions and denies an already consumed decision" do
    read = prepare.value
    write = prepare(work, **documents).value
    selection = { path: "/decide", decision: "approve", plans: selection(read, write) }
    list = api(:ok, page: 1)["data"]
    expect(list.fetch("plans")).to contain_exactly(read, write)
    expect(list).to include("page" => 1, "more" => false)
    expect(response.body).not_to include(run.input, secret, ticket.description.to_s.presence || "Private")
    expect(response.headers["Cache-Control"]).to include("no-store")
    expect(api(:ok, **selection)["data"].fetch("results").map { |r| r["status"] }).to eq(%w[approved approved])
    expect(api(:conflict, **selection).dig("error", "code")).to eq("R409-COWORKERS-031")
    expect(api(:ok, **selection.merge(decision: "revoke"))["data"]["results"].map { |r| r["status"] }).to eq(%w[revoked revoked])
    expect(api(:ok, page: 1).dig("data", "plans")).to be_empty
  end

  it "rejects account mismatches, revoked devices, unsupported keys and remote sessions" do
    plan = prepare.value
    api(:forbidden, expected_account_id: SecureRandom.uuid, page: 1)
    api(:unprocessable_content, path: "/decide", plans: [ plan ], decision: "approve")
    api(:unprocessable_content, path: "/decide", plans: selection(plan), decision: "publish")
    api(:unprocessable_content, page: 1, account_id: account.id)
    host! "www.example.com"
    api(:not_found, page: 1)
    host! "127.0.0.1"
    device.update!(revoked_at: Time.current)
    api(:not_found, page: 1)
    expect(ticket.reload.execution_version).to eq(0)
  end

  it "leaves a stale plan undecided" do
    plan = prepare.value
    ticket.update!(title: "New goal")
    result = api(:conflict, path: "/decide", plans: selection(plan), decision: "approve")
    expect(result.dig("error", "code")).to eq("R409-COWORKERS-032")
    expect(branch.status).to eq("pending")
    expect(ticket.reload.execution_destination).to eq("legacy")
  end
end
