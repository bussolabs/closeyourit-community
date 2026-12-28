# frozen_string_literal: true

require "rails_helper"

RSpec.describe "Member server nightly updates", type: :request do
  let(:owner) { create(:account) }
  let(:organization) { create(:organization) }
  let(:host) { create(:server_host, :up, organization:) }

  before do
    create(:membership, account: owner, organization:, role: :owner)
    create(:server_host_token, host:)
  end

  def sign_in(account)
    post login_path, params: { email: account.email, password: "Secret123!" }
  end

  def switch(value, **extra)
    patch member_monitoring_server_nightly_updates_path(host), params: { enabled: value, confirm: 1, **extra }
  end

  it "turns the nightly updates on and off" do
    sign_in(owner)
    switch("1")
    expect(response).to redirect_to(member_monitoring_server_path(host, tab: "operations"))
    expect(host.reload.nightly_updates).to be(true)

    switch("0")
    expect(host.reload.nightly_updates).to be(false)
  end

  it "asks for the confirmation" do
    sign_in(owner)
    patch member_monitoring_server_nightly_updates_path(host), params: { enabled: "1" }

    expect(response).to have_http_status(:unprocessable_content)
    expect(host.reload.nightly_updates).to be(false)
  end

  it "refuses a server that hosts a database" do
    host.update!(database_snapshot: { "databases" => [ { "name" => "app" } ] })
    sign_in(owner)
    switch("1")

    expect(host.reload.nightly_updates).to be(false)
    expect(flash[:alert]).to eq(I18n.t("member.servers.nightly_updates.database_excluded"))
  end

  it "does not let a member without the permission change it" do
    viewer = create(:account)
    create(:membership, account: viewer, organization:, role: :member)
    sign_in(viewer)
    switch("1")

    expect(host.reload.nightly_updates).to be(false)
  end

  it "does not reach a server of another organization" do
    other = create(:server_host)
    sign_in(owner)
    patch member_monitoring_server_nightly_updates_path(other), params: { enabled: "1", confirm: 1 }

    expect(other.reload.nightly_updates).to be(false)
  end

  %w[it en].each do |locale|
    it "shows the outcome of the last nights in #{locale}" do
      owner.update!(locale:)
      create(:server_nightly_run, :stopped, host:, organization:, reason_count: 2)
      sign_in(owner)
      get member_monitoring_server_path(host, tab: "operations")

      expect(response).to have_http_status(:ok)
      expect(response.body).to include("server-nightly-updates", "server-nightly-run")
      expect(response.body).to include(
        ERB::Util.html_escape(I18n.t("member.servers.nightly_updates.reasons.services_failed", count: 2, locale:))
      )
    end
  end
end
