# frozen_string_literal: true

require "rails_helper"

RSpec.describe "Local member Coworkers chat", type: :request do
  let(:organization) { create(:organization) }
  let(:password) { SecureRandom.hex(16) + "Aa1!" }
  let(:account) { create(:account, password:, password_confirmation: password) }
  let!(:membership) { create(:membership, account:, organization:, role: :owner) }
  let(:team) { Coworkers::Teams::Manage.call(account:, organization:, action: :create, name: "LegalBloom").value }
  let(:channel) { "team-#{team.id}" }

  around do |example|
    previous = ENV["COWORKERS_ENABLED"]
    ENV["COWORKERS_ENABLED"] = "true"
    example.run
  ensure
    ENV["COWORKERS_ENABLED"] = previous
  end

  def sign_in
    post login_path, params: { email: account.email, password: }
  end

  before do
    host! "127.0.0.1"
    sign_in
  end

  def chat
    Nokogiri::HTML(response.body).at_css("[data-test='coworkers-chat']")
  end

  it "opens the pinned director first and offers a keyboard accessible composer" do
    team
    get member_coworker_chat_path
    expect(response).to have_http_status(:ok)
    expect(response.headers["Cache-Control"]).to include("no-store")
    expect(chat.css("nav [data-channel]").map { |link| link["data-channel"] }).to eq([ "director", channel ])
    expect(chat.at_css("nav [aria-current='page']")["data-channel"]).to eq("director")
    expect(chat.at_css("textarea[name='input'][aria-label][required]")).to be_present
    expect(chat.css("form[action*='favorite']")).to be_empty
  end

  it "saves local text as the authenticated human and escapes it on refresh" do
    get member_coworker_chat_path(channel:)
    token = chat.at_css("input[name='token']")["value"]
    expect do
      post member_coworker_chat_path, params: { channel:, input: "<script>alert(1)</script>", token: }
    end.to change(Chat::Message, :count).by(1)
    expect(response).to redirect_to(member_coworker_chat_path(channel:))
    expect(Chat::Message.last).to have_attributes(author: account, puck_author_id: nil)
    post member_coworker_chat_path, params: { channel:, read: "1", refresh: "1" }
    expect(response).to have_http_status(:ok)
    expect(response.body).to include("&lt;script&gt;")
    expect(response.body).not_to include("<script>")
  end

  it "preserves personal favorites across sessions" do
    token = Coworkers::Rooms::History.call(account:, organization:, channel:).value.token
    put favorite_member_coworker_chat_path, params: { channel:, selected: "1", token: }
    expect(response).to have_http_status(:see_other)
    delete logout_path
    sign_in
    get member_coworker_chat_path(channel:)
    expect(response).to have_http_status(:ok)
    expect(chat.at_css("input[name='selected']")["value"]).to eq("0")
    expect(chat.at_css("nav [data-channel]")["data-channel"]).to eq("director")
  end

  it "denies forged authors and attempts to unpin the director" do
    expect do
      post member_coworker_chat_path, params: { channel:, body: "Fake", puck_author_id: SecureRandom.uuid }
      expect(response).to have_http_status(:not_found)
    end.not_to change(Chat::Message, :count)
    put favorite_member_coworker_chat_path, params: { channel: "director", selected: "0" }
    expect(response).to have_http_status(:not_found)
  end

  it "refuses access via a public host" do
    host! "www.example.com"
    sign_in
    get member_coworker_chat_path
    expect(response).to have_http_status(:not_found)
  end

  it "denies reads and writes while impersonating a legitimate member" do
    operator = create(:account, god: true)
    create(:membership, account: operator, organization:, role: :admin)
    sign_in_god(operator)
    start_impersonation_as(operator, account_id: account.id)
    expect(Accounts::Session.exists?(account_id: operator.id, impersonated_account_id: account.id)).to be(true)
    expect_local_denial
  end

  it "rejects a configured remote runtime even for an allowed account" do
    keys = %w[COWORKERS_RUNTIME COWORKERS_ORGANIZATION_ID COWORKERS_ACCOUNT_IDS]
    previous = keys.index_with { |key| ENV[key] }
    ENV.update(keys.zip([ "remote", organization.id, account.id ]).to_h)
    expect(Coworkers.available_to?(account:, organization:)).to be(true)
    expect_local_denial
  ensure
    ENV.update(previous)
  end

  def expect_local_denial
    get member_coworker_chat_path(channel:, refresh: 1)
    expect(response).to have_http_status(:not_found)
    post member_coworker_chat_path, params: { channel:, body: "Blocked" }
    expect(response).to have_http_status(:not_found)
    put favorite_member_coworker_chat_path, params: { channel:, selected: "1" }
    expect(response).to have_http_status(:not_found)
    expect(Coworkers::Room.where(organization:)).to be_empty
  end

  it "keeps search and message text out of URLs, referrers and the application debug log" do
    token = Coworkers::Rooms::History.call(account:, organization:, channel:).value.token
    marker = "ChatPrivacy#{SecureRandom.hex(6)}"
    io = StringIO.new
    logger = ActiveSupport::Logger.new(io)
    Rails.logger.broadcast_to(logger)
    post member_coworker_chat_path, params: { token:, input: marker, channel: }
    expect(response).to have_http_status(:see_other)
    post member_coworker_chat_path, params: { read: "1", channel:, query: marker, refresh: "1" }
    expect(response.headers["Referrer-Policy"]).to eq("same-origin")
    expect(response.body).to include(marker)
    expect(request.fullpath).not_to include(marker)
    expect(io.string).to include("Parameters:")
    expect(io.string.include?(marker)).to be(false)
    expect(io.string.include?(token)).to be(false)
  ensure
    Rails.logger.stop_broadcasting_to(logger) if logger
  end

  it "rejects a stale page on refresh and in the general chat controller" do
    manager = create(:membership, organization:).account
    Authorization::AccountPermission.create!(account: manager, organization:, permission_key: "organization.manage", effect: :allow)
    Coworkers::Teams::Manage.call(account:, organization:, action: :add_member, team_id: team.id, account_id: manager.id)
    token = Coworkers::Rooms::History.call(account:, organization:, channel:).value.token
    id = Coworkers::Rooms::Post.call(account:, organization:, channel:, token:, body: "Blocked history").value.conversation_id
    get member_chat_conversation_path(id)
    expect(response).to have_http_status(:not_found)
    result = Coworkers::Teams::Manage.call(account: manager, organization:, action: :remove_member, team_id: team.id, account_id: account.id)
    expect(result).to be_ok
    post member_coworker_chat_path, params: { read: "1", channel:, refresh: "1", query: "Blocked" }
    expect(response).to have_http_status(:not_found)
    expect(response.body).not_to include("Blocked history")
  end

  it "responds with a localized validation error before creating a conversation" do
    token = Coworkers::Rooms::History.call(account:, organization:, channel:).value.token
    expect do
      post member_coworker_chat_path, params: { token:, input: "   ", channel: }
    end.not_to change(Chat::Conversation, :count)
    expect(response).to have_http_status(:unprocessable_content)
    expect(chat.at_css("textarea[aria-invalid='true']")).to be_present
  end

  it "does not serve a refresh after sign-out" do
    delete logout_path
    post member_coworker_chat_path, params: { read: "1", channel:, refresh: "1" }
    expect(response).to redirect_to(login_path)
    expect(response.body).not_to include("data-chat-revision")
  end

  it "refuses an expired form without redisplaying a stale audience or the draft" do
    token = Coworkers::Rooms::History.call(account:, organization:, channel:).value.token
    travel 9.hours do
      post member_coworker_chat_path, params: { token:, input: "Sensitive draft", channel: }
    end
    expect(response).to have_http_status(:not_found)
    expect(response.body).not_to include("Sensitive draft")
    expect(response.body).to include("coworkers-chat-expired")
  end
end
