# frozen_string_literal: true

require "rails_helper"

RSpec.describe "Local team knowledge", type: :request do
  let(:organization) { create(:organization) }
  let(:passphrase) { SecureRandom.hex(16) + "Aa1!" }
  let(:account) { create(:account, password: passphrase, password_confirmation: passphrase) }
  let!(:membership) { create(:membership, account:, organization:, role: :owner) }
  let(:team) { Coworkers::Teams::Manage.call(account:, organization:, action: :create, name: "LegalBloom").value }
  let(:project) { create(:project, organization:) }
  let(:scope) { { team_id: team.id } }
  let(:input) { { title: "Context", body: "Protected % text", source: "Council minutes" } }
  let(:entry) { Coworkers::KnowledgeEntry.where(team_id: team.id).sole }

  around do |example|
    previous = ENV["COWORKERS_ENABLED"]
    ENV["COWORKERS_ENABLED"] = "true"
    example.run
  ensure
    ENV["COWORKERS_ENABLED"] = previous
  end

  before do
    host! "127.0.0.1"
    post login_path, params: { email: account.email, password: passphrase }
  end

  def token
    get member_coworker_knowledge_path(**scope)
    expect(response).to have_http_status(:ok)
    Nokogiri::HTML(response.body).at_css("input[name=token]")["value"]
  end

  def suggest(**options)
    post member_coworker_knowledge_path, params: { **scope, input:, token:, **options }
  end

  def review(**options)
    post decide_member_coworker_knowledge_path, params: { **scope, token:, command: "approve", id: entry.id,
                                                         version: entry.version, confirm: "1", **options }
  end

  it "offers an empty state and refuses non-local sessions and unknown scopes" do
    get member_coworker_knowledge_path
    expect(response.body).to include("knowledge-empty")
    get member_coworker_knowledge_path, env: { "REMOTE_ADDR" => "203.0.113.1" }
    expect(response).to have_http_status(:not_found)
    get member_coworker_knowledge_path(**scope, project_id: project.id)
    expect(response).to have_http_status(:not_found)
  end

  it "requires a separate authorized decision, filters searches and keeps retired versions out of scope" do
    suggest(command: "approve", author_id: SecureRandom.uuid, run_id: SecureRandom.uuid)
    expect(response).to have_http_status(:see_other)
    follow_redirect!
    expect(response.body).to include("Protected % text", "Council minutes")
    expect(entry).to have_attributes(status: "pending", author_id: account.id, source_run_id: nil)
    review(confirm: "0")
    expect(entry.reload.status).to eq("pending")
    review
    follow_redirect!
    expect(response.body).to include("Protected % text")
    expect(response.headers["Cache-Control"]).to include("no-store")
    expect(response.headers["Referrer-Policy"]).to eq("same-origin")
    post search_member_coworker_knowledge_path, params: { **scope, query: "No match" }
    expect(response.body).not_to include("Protected % text")
    post search_member_coworker_knowledge_path, params: { **scope, query: "%" }
    expect(response.body).to include("Protected % text")
    review(command: "retire")
    follow_redirect!
    expect(response.body).not_to include("Protected % text")
    get member_coworker_knowledge_path(**scope, view: "history")
    expect(response.body).to include("Protected % text")
    membership.destroy!
    get member_coworker_knowledge_path(**scope, view: "history")
    expect(response.body).not_to include("Protected % text")
  end

  it "refuses invalid receipts, forged scopes, impersonation and stale approval rights" do
    suggest(token: nil)
    expect(response).to have_http_status(:not_found)
    suggest
    membership.update!(role: :member)
    review
    expect(response).to have_http_status(:not_found)
    expect(entry.reload.status).to eq("pending")
    operator = create(:account, god: true)
    create(:membership, account: operator, organization:, role: :admin)
    sign_in_god(operator)
    start_impersonation_as(operator, account_id: account.id)
    get member_coworker_knowledge_path(**scope)
    expect(response).to have_http_status(:not_found)
  end

  it "keeps submitted content and searches out of logs and error redirects" do
    marker = "Confidential#{SecureRandom.hex(5)}"
    io = StringIO.new
    logger = ActiveSupport::Logger.new(io)
    Rails.logger.broadcast_to(logger)
    suggest(input: input.merge(body: marker))
    expect(response).to have_http_status(:see_other)
    review
    post search_member_coworker_knowledge_path, params: { **scope, query: marker }
    expect(response.body).to include(marker)
    suggest(input: input.merge(title: "", body: marker))
    expect(response.body).not_to include(marker)
    expect(response.location.to_s).not_to include(marker)
    expect(io.string).not_to include(marker)
  ensure
    Rails.logger.stop_broadcasting_to(logger)
  end
end
