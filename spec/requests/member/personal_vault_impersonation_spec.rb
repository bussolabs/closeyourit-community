# frozen_string_literal: true

require "rails_helper"

RSpec.describe "Personal vault during support impersonation", type: :request do
  let(:operator) { create(:account, god: true) }
  let(:owner) { create(:account) }
  let(:organization) { create(:organization) }
  let(:host) { create(:agent_host, organization:) }

  before do
    create(:membership, account: owner, organization:, role: :owner)
    create(:membership, account: operator, organization:, role: :admin)
    sign_in_god(operator)
    start_impersonation_as(operator, account_id: owner.id)
    expect(Accounts::Session.exists?(account_id: operator.id, impersonated_account_id: owner.id)).to be(true)
  end

  {
    member_personal_secrets_path: %i[get post],
    member_personal_secret_path: %i[delete],
    reveal_member_personal_secret_path: %i[get],
    member_personal_secret_versions_path: %i[get],
    reveal_member_personal_secret_version_path: %i[get],
    rollback_member_personal_secret_version_path: %i[post],
    member_personal_secret_assets_path: %i[get post],
    new_member_personal_secret_asset_path: %i[get],
    member_personal_secret_asset_path: %i[delete],
    download_member_personal_secret_asset_path: %i[get],
    versions_member_personal_secret_asset_path: %i[get],
    rollback_member_personal_secret_asset_path: %i[post],
    purge_member_personal_secret_asset_path: %i[delete],
    member_agents_claude_credential_path: %i[get patch delete],
    member_agent_claude_credential_path: %i[patch delete]
  }.each do |route, verbs|
    verbs.each do |verb|
      it "forbids #{verb} on #{route} before record lookup or audit" do
        args = case route.to_s
        when /agent_claude/ then [ host ]
        when /_version_path/ then [ SecureRandom.uuid, SecureRandom.uuid ]
        when /_secrets_path|_assets_path|^new_|agents_claude/ then []
        else [ SecureRandom.uuid ]
        end

        expect {
          process verb, public_send(route, *args), params: { confirm: "1" }
        }.not_to change { [ Secrets::Personal::Event.count, Secrets::Personal::AssetEvent.count ] }
        expect(response).to have_http_status(:forbidden)
      end
    end
  end

  it "keeps the vault overview without personal counts or navigation" do
    get member_vault_path
    expect(response).to have_http_status(:ok)
    expect(response.body.include?("vault-count-personal")).to be(false)
    expect(response.body.include?("member-nav-vault-personal")).to be(false)
  end

  it "does not offer personal variables on a host" do
    expect(Agents::ClaudeCredentials::SecretOptions).not_to receive(:call)
    get member_agent_path(host), params: { tab: "details" }
    expect(response).to have_http_status(:ok)
  end
end
