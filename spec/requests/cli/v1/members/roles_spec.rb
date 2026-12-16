# frozen_string_literal: true

require "rails_helper"

RSpec.describe "Cli::V1::Members::Roles", type: :request do
  let(:account) { create(:account) }
  let(:organization) { create(:organization) }

  before { create(:membership, account:, organization:, role: :owner) }

  let(:secret) { Accounts::ApiTokens::Issue.call(account:, organization:, name: "CLI").value[:secret] }
  let(:headers) { { "Authorization" => "Bearer #{secret}" } }

  describe "protected membership regression coverage" do
    let(:actor) { create(:account) }
    let!(:actor_membership) { create(:membership, account: actor, organization:, role: :admin) }
    let(:actor_headers) do
      token = Accounts::ApiTokens::Issue.call(account: actor, organization:, name: "regression").value[:secret]
      { "Authorization" => "Bearer #{token}" }
    end

    %i[owner god].each do |recipient|
      it "preserves #{recipient} membership and grants when a manager is denied" do
        owner = organization.memberships.owner.sole
        Authorization::SetAccountPermissions.call(organization:, account: actor,
                                                  allow_keys: [ "members.manage" ], actor: owner.account)
        subject = recipient == :owner ? owner : create(:membership, organization:, role: :admin, account: create(:account, god: true))
        permission = create(:account_permission, account: subject.account, organization:,
                            permission_key: "members.view", effect: :allow)
        token = Accounts::ApiTokens::Issue.call(account: subject.account, organization:, name: "protected").value[:token]
        original = subject.attributes
        expect(Rails.logger).to receive(:warn).with(
          "Protected member update denied (CLI) — account=#{actor.id} " \
          "org=#{organization.id} target=#{subject.id} path=/cli/v1/members/#{subject.id}/role"
        ).and_call_original

        put "/cli/v1/members/#{subject.id}/role", headers: actor_headers, params: { confirm: "1", role: "member" }

        expect(response).to have_http_status(:forbidden)
        expect(response.parsed_body["error"]).to include("code" => "R403-CLIAUTH-002", "message" => "Only the organization owner or a global administrator can remove this member or change their role.")
        expect(subject.reload.attributes).to eq(original)
        expect(permission.reload.effect).to eq("allow")
        expect(token.reload.revoked_at).to be_nil
      end
    end

    it "does not inherit a god browser session while using a manager bearer token" do
      owner = organization.memberships.owner.sole
      Authorization::SetAccountPermissions.call(organization:, account: actor,
                                                allow_keys: [ "members.manage" ], actor: owner.account)
      god = create(:account, god: true)
      create(:membership, account: god, organization:, role: :admin)
      sign_in_god(god)
      start_impersonation_as(god, account_id: actor.id)
      expect(Accounts::Session.exists?(account_id: god.id, impersonated_account_id: actor.id)).to be(true)
      subject = owner

      put "/cli/v1/members/#{subject.id}/role", headers: actor_headers, params: { confirm: "1", role: "member" }

      expect(response).to have_http_status(:forbidden)
      expect(response.parsed_body["error"]["code"]).to eq("R403-CLIAUTH-002")
      expect(subject.reload.role).to eq("owner")
    end

    it "checks permissions before confirmation and protected targets" do
      actor_membership.update!(role: :member)
      subject = organization.memberships.owner.sole
      expect(Rails.logger).not_to receive(:warn).with(/Protected member/)

      put "/cli/v1/members/#{subject.id}/role", headers: actor_headers, params: { role: "member" }

      expect(response).to have_http_status(:forbidden)
      expect(response.parsed_body["error"]["code"]).to eq("R403-CLIAUTH-002")
      expect(subject.reload.role).to eq("owner")
    end

    it "requires confirmation even for a privileged actor" do
      actor.update!(god: true)
      subject = organization.memberships.owner.sole

      put "/cli/v1/members/#{subject.id}/role", headers: actor_headers, params: { role: "member" }

      expect(response).to have_http_status(:unprocessable_content)
      expect(response.parsed_body["error"]["code"]).to eq("R422-CONFIRM-001")
      expect(subject.reload.role).to eq("owner")
    end

    it "does not modify a protected target in another organization" do
      subject = create(:membership, account: create(:account, god: true), role: :admin)

      put "/cli/v1/members/#{subject.id}/role", headers: actor_headers, params: { confirm: "1", role: "member" }

      expect(response).to have_http_status(:not_found)
      expect(subject.reload.role).to eq("admin")
    end

    it "allows a global administrator to act on themselves" do
      actor.update!(god: true)
      organization.memberships.owner.first || create(:membership, organization:, role: :owner)
      subject = actor_membership

      put "/cli/v1/members/#{subject.id}/role", headers: actor_headers, params: { confirm: "1", role: "member" }

      expect(response).to have_http_status(:ok)
      expect(subject.reload.role).to eq("member")
    end

    it "allows a non-privileged manager to act on themselves" do
      owner = organization.memberships.owner.sole
      Authorization::SetAccountPermissions.call(organization:, account: actor,
                                                allow_keys: [ "members.manage" ], actor: owner.account)
      subject = actor_membership

      put "/cli/v1/members/#{subject.id}/role", headers: actor_headers, params: { confirm: "1", role: "member" }

      expect(response).to have_http_status(:ok)
      expect(subject.reload.role).to eq("member")
    end
  end

  # Membership bersaglio: un altro account, ruolo member, nella stessa org.
  let!(:target) { create(:membership, organization:, role: :member) }

  it "senza bearer → 401" do
    put "/cli/v1/members/#{target.id}/role", params: { role: "admin" }
    expect(response).to have_http_status(:unauthorized)
  end

  it "owner cambia ruolo → 200 e membership aggiornata" do
    put "/cli/v1/members/#{target.id}/role", headers: headers, params: { confirm: "1", role: "admin" }

    expect(response).to have_http_status(:ok)
    expect(response.parsed_body["data"]["membership_role"]).to eq("admin")
    expect(target.reload.role).to eq("admin")
  end

  it "ruolo non valido → 422 R422-MEMBER-001" do
    put "/cli/v1/members/#{target.id}/role", headers: headers, params: { confirm: "1", role: "owner" }

    expect(response).to have_http_status(:unprocessable_content)
    expect(response.parsed_body["error"]["code"]).to match(/\AR422-MEMBER-/)
    expect(target.reload.role).to eq("member")
  end

  it "preserves the last owner even for a god acting on themselves" do
    account.update!(god: true)
    subject = organization.memberships.find_by!(account:)

    put "/cli/v1/members/#{subject.id}/role", headers: headers, params: { confirm: "1", role: "member" }

    expect(response).to have_http_status(:unprocessable_content)
    expect(response.parsed_body["error"]["code"]).to eq("R422-MEMBER-002")
    expect(subject.reload.role).to eq("owner")
  end

  it "membership di un'altra org → 404 (anti-BOLA, set_membership prima del gate)" do
    other = create(:membership, role: :member)

    put "/cli/v1/members/#{other.id}/role", headers: headers, params: { role: "admin" }
    expect(response).to have_http_status(:not_found)
  end

  it "membro senza members.manage → 403 e membership invariata" do
    member = create(:account)
    create(:membership, account: member, organization:, role: :member)
    member_secret = Accounts::ApiTokens::Issue.call(account: member, organization:, name: "CLI").value[:secret]

    put "/cli/v1/members/#{target.id}/role",
        headers: { "Authorization" => "Bearer #{member_secret}" }, params: { role: "admin" }

    expect(response).to have_http_status(:forbidden)
    expect(response.parsed_body["error"]["code"]).to eq("R403-CLIAUTH-002")
    expect(target.reload.role).to eq("member")
  end

  # CYRA-1236 — same rule as the pages: a non-privileged manager cannot change the role of the owner
  # or a god; owner and god still can.
  context "protected targets" do
    let!(:god_membership) { create(:membership, account: create(:account, god: true), organization:, role: :admin) }
    let(:owner_membership) { organization.memberships.find_by(account_id: account.id) }
    let(:manager) { create(:account) }
    let(:manager_headers) do
      manager_secret = Accounts::ApiTokens::Issue.call(account: manager, organization:, name: "CLI").value[:secret]
      { "Authorization" => "Bearer #{manager_secret}" }
    end

    before do
      create(:membership, account: manager, organization:, role: :member)
      Authorization::SetAccountPermissions.call(organization:, account: manager,
                                                allow_keys: [ "members.manage" ], actor: account)
    end

    it "a non-privileged manager cannot change the role of a god → 403 with the explanation" do
      put "/cli/v1/members/#{god_membership.id}/role", headers: manager_headers, params: { confirm: "1", role: "member" }

      expect(response).to have_http_status(:forbidden)
      expect(response.parsed_body["error"]["code"]).to eq("R403-CLIAUTH-002")
      expect(response.parsed_body["error"]["message"]).to eq("Only the organization owner or a global administrator can remove this member or change their role.")
      expect(god_membership.reload.role).to eq("admin")
    end

    it "a non-privileged manager cannot change the role of the owner → 403 with the explanation" do
      put "/cli/v1/members/#{owner_membership.id}/role", headers: manager_headers, params: { confirm: "1", role: "admin" }

      expect(response).to have_http_status(:forbidden)
      expect(response.parsed_body["error"]["message"]).to eq("Only the organization owner or a global administrator can remove this member or change their role.")
      expect(owner_membership.reload.role).to eq("owner")
    end

    it "a non-privileged manager still changes the role of another manager → 200" do
      target.update!(role: :admin)
      put "/cli/v1/members/#{target.id}/role", headers: manager_headers, params: { confirm: "1", role: "member" }

      expect(response).to have_http_status(:ok)
      expect(target.reload.role).to eq("member")
    end

    it "the owner changes the role of a god → 200" do
      put "/cli/v1/members/#{god_membership.id}/role", headers: headers, params: { confirm: "1", role: "member" }

      expect(response).to have_http_status(:ok)
      expect(god_membership.reload.role).to eq("member")
    end
  end
end
