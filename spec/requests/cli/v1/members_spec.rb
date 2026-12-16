# frozen_string_literal: true

require "rails_helper"

RSpec.describe "Cli::V1::Members", type: :request do
  let(:account) { create(:account) }
  let(:organization) { create(:organization) }
  let(:secret) { Accounts::ApiTokens::Issue.call(account:, organization:, name: "CLI").value[:secret] }
  let(:headers) { { "Authorization" => "Bearer #{secret}" } }

  it "senza bearer → 401" do
    get "/cli/v1/members"
    expect(response).to have_http_status(:unauthorized)
  end

  describe "protected membership regression coverage" do
    let(:actor) { create(:account) }
    let!(:actor_membership) { create(:membership, account: actor, organization:, role: :admin) }
    let(:actor_headers) do
      token = Accounts::ApiTokens::Issue.call(account: actor, organization:, name: "regression").value[:secret]
      { "Authorization" => "Bearer #{token}" }
    end

    %i[owner god].each do |recipient|
      it "preserves #{recipient} membership and grants when a manager is denied" do
        owner = create(:membership, organization:, role: :owner)
        Authorization::SetAccountPermissions.call(organization:, account: actor,
                                                  allow_keys: [ "members.manage" ], actor: owner.account)
        subject = recipient == :owner ? owner : create(:membership, organization:, role: :admin, account: create(:account, god: true))
        permission = create(:account_permission, account: subject.account, organization:,
                            permission_key: "members.view", effect: :allow)
        token = Accounts::ApiTokens::Issue.call(account: subject.account, organization:, name: "protected").value[:token]
        original = subject.attributes
        expect(Rails.logger).to receive(:warn).with(
          "Protected member destroy denied (CLI) — account=#{actor.id} " \
          "org=#{organization.id} target=#{subject.id} path=/cli/v1/members/#{subject.id}"
        ).and_call_original

        delete "/cli/v1/members/#{subject.id}", headers: actor_headers, params: { confirm: "1" }

        expect(response).to have_http_status(:forbidden)
        expect(response.parsed_body["error"]).to include("code" => "R403-CLIAUTH-002", "message" => "Only the organization owner or a global administrator can remove this member or change their role.")
        expect(subject.reload.attributes).to eq(original)
        expect(permission.reload.effect).to eq("allow")
        expect(token.reload.revoked_at).to be_nil
      end
    end

    it "does not inherit a god browser session while using a manager bearer token" do
      owner = create(:membership, organization:, role: :owner)
      Authorization::SetAccountPermissions.call(organization:, account: actor,
                                                allow_keys: [ "members.manage" ], actor: owner.account)
      god = create(:account, god: true)
      create(:membership, account: god, organization:, role: :admin)
      sign_in_god(god)
      start_impersonation_as(god, account_id: actor.id)
      expect(Accounts::Session.exists?(account_id: god.id, impersonated_account_id: actor.id)).to be(true)
      subject = owner

      delete "/cli/v1/members/#{subject.id}", headers: actor_headers, params: { confirm: "1" }

      expect(response).to have_http_status(:forbidden)
      expect(response.parsed_body["error"]["code"]).to eq("R403-CLIAUTH-002")
      expect(subject.reload.role).to eq("owner")
    end

    it "checks permissions before confirmation and protected targets" do
      actor_membership.update!(role: :member)
      subject = create(:membership, organization:, role: :owner)
      expect(Rails.logger).not_to receive(:warn).with(/Protected member/)

      delete "/cli/v1/members/#{subject.id}", headers: actor_headers

      expect(response).to have_http_status(:forbidden)
      expect(response.parsed_body["error"]["code"]).to eq("R403-CLIAUTH-002")
      expect(subject.reload.role).to eq("owner")
    end

    it "requires confirmation even for a privileged actor" do
      actor.update!(god: true)
      subject = create(:membership, organization:, role: :owner)

      delete "/cli/v1/members/#{subject.id}", headers: actor_headers

      expect(response).to have_http_status(:unprocessable_content)
      expect(response.parsed_body["error"]["code"]).to eq("R422-CONFIRM-001")
      expect(subject.reload.role).to eq("owner")
    end

    it "does not modify a protected target in another organization" do
      subject = create(:membership, account: create(:account, god: true), role: :admin)

      delete "/cli/v1/members/#{subject.id}", headers: actor_headers, params: { confirm: "1" }

      expect(response).to have_http_status(:not_found)
      expect(subject.reload.role).to eq("admin")
    end

    it "allows a global administrator to act on themselves" do
      actor.update!(god: true)
      organization.memberships.owner.first || create(:membership, organization:, role: :owner)
      subject = actor_membership

      delete "/cli/v1/members/#{subject.id}", headers: actor_headers, params: { confirm: "1" }

      expect(response).to have_http_status(:no_content)
      expect(Connections::Membership.exists?(subject.id)).to be(false)
    end

    it "allows a non-privileged manager to act on themselves" do
      owner = create(:membership, organization:, role: :owner)
      Authorization::SetAccountPermissions.call(organization:, account: actor,
                                                allow_keys: [ "members.manage" ], actor: owner.account)
      subject = actor_membership

      delete "/cli/v1/members/#{subject.id}", headers: actor_headers, params: { confirm: "1" }

      expect(response).to have_http_status(:no_content)
      expect(Connections::Membership.exists?(subject.id)).to be(false)
    end
  end

  context "owner (members.manage)" do
    before { create(:membership, account:, organization:, role: :owner) }

    [ false, true ].each do |god|
      [ { name: "Changed" }, { handle: "changed" }, { name: "Changed", handle: "changed" } ].each do |attributes|
        it "rejects shared #{attributes.keys.join(" and ")} for an owner with god=#{god}" do
          account.update!(god: god)
          target = create(:membership, organization: organization)
          other = create(:membership, account: target.account)
          original = target.account.attributes

          patch "/cli/v1/members/#{target.id}", headers: headers, params: attributes

          expect(response).to have_http_status(:unprocessable_content)
          error = response.parsed_body.fetch("error")
          expect(error.fetch("message")).to eq(I18n.t("member.members.shared_identity_error"))
          expect(error.fetch("details").keys).to match_array(attributes.keys.map(&:to_s))
          expect(other.reload.account.attributes).to eq(original)
        end
      end
    end

    it "accepts normalized equivalent shared names with omitted fields" do
      target = create(:membership, organization: organization)
      create(:membership, account: target.account)
      original = target.account.attributes
      patch "/cli/v1/members/#{target.id}", headers: headers,
                                            params: { handle: " #{target.account.handle.upcase} " }
      expect(response).to have_http_status(:ok)
      expect(target.account.reload.attributes).to eq(original)
    end

    it "accepts a shared name that differs only in letter case and keeps the stored one" do
      target = create(:membership, organization: organization)
      create(:membership, account: target.account)
      original = target.account.attributes
      patch "/cli/v1/members/#{target.id}", headers: headers, params: { name: target.account.name.swapcase }
      expect(response).to have_http_status(:ok)
      expect(target.account.reload.attributes).to eq(original)
    end

    it "index → 200 con account_id, email e membership_role" do
      client = create(:account, email: "client@example.com")
      create(:membership, account: client, organization:, role: :customer)

      get "/cli/v1/members", headers: headers

      expect(response).to have_http_status(:ok)
      rows = response.parsed_body["data"]
      expect(rows.map { |r| r["email"] }).to include("client@example.com", account.email)
      row = rows.find { |r| r["email"] == "client@example.com" }
      expect(row["account_id"]).to eq(client.id)
      expect(row["membership_role"]).to eq("customer")
      expect(response.parsed_body["meta"]).to include("total")
    end

    it "esclude i membri di un'altra org (anti-BOLA)" do
      other = create(:membership) # altra org

      get "/cli/v1/members", headers: headers

      ids = response.parsed_body["data"].map { |r| r["account_id"] }
      expect(ids).not_to include(other.account_id)
    end

    it "update → 200 e aggiorna l'anagrafica dell'account" do
      target = create(:membership, organization:, role: :member)

      patch "/cli/v1/members/#{target.id}", headers: headers,
                                            params: { name: "Nuovo Nome", handle: "nuovo_handle" }

      expect(response).to have_http_status(:ok)
      expect(target.account.reload.name).to eq("Nuovo Nome")
      expect(target.account.handle).to eq("nuovo_handle")
    end

    it "update con email invalida → 422 R422-ACCOUNT-001" do
      target = create(:membership, organization:, role: :member)

      patch "/cli/v1/members/#{target.id}", headers: headers, params: { email: "non-una-email" }

      expect(response).to have_http_status(:unprocessable_content)
      expect(response.parsed_body["error"]["code"]).to eq("R422-ACCOUNT-001")
    end

    it "update di una membership di un'altra org → 404 (anti-BOLA)" do
      other = create(:membership, role: :member)

      patch "/cli/v1/members/#{other.id}", headers: headers, params: { name: "X" }
      expect(response).to have_http_status(:not_found)
    end

    it "destroy → 204 e rimuove il membro dall'org" do
      target = create(:membership, organization:, role: :member)

      delete "/cli/v1/members/#{target.id}", params: { confirm: "1" }, headers: headers

      expect(response).to have_http_status(:no_content)
      expect(Connections::Membership.exists?(target.id)).to be(false)
    end

    it "destroy dell'ultimo owner → 422 R422-MEMBER-004 (guard)" do
      account.update!(god: true)
      owner_membership = organization.memberships.owner.find_by(account_id: account.id)

      delete "/cli/v1/members/#{owner_membership.id}", params: { confirm: "1" }, headers: headers

      expect(response).to have_http_status(:unprocessable_content)
      expect(response.parsed_body["error"]["code"]).to eq("R422-MEMBER-004")
      expect(Connections::Membership.exists?(owner_membership.id)).to be(true)
    end

    it "destroy di una membership di un'altra org → 404 (anti-BOLA)" do
      other = create(:membership, role: :member)

      delete "/cli/v1/members/#{other.id}", headers: headers
      expect(response).to have_http_status(:not_found)
    end
  end

  # members.edit consente la modifica anagrafica; forbid_protected_target! protegge owner/god.
  context "attore con members.edit (non privilegiato)" do
    let(:owner_account) { create(:account) }

    before do
      create(:membership, account:, organization:, role: :member)
      create(:membership, account: owner_account, organization:, role: :owner)
      Authorization::SetAccountPermissions.call(organization:, account:,
                                                allow_keys: [ "members.edit" ], actor: owner_account)
    end

    it "modifica un membro normale → 200" do
      target = create(:membership, organization:, role: :member)

      patch "/cli/v1/members/#{target.id}", headers: headers, params: { name: "Rinominato" }

      expect(response).to have_http_status(:ok)
      expect(target.account.reload.name).to eq("Rinominato")
    end

    it "NON può modificare l'owner (target protetto) → 403" do
      owner_membership = organization.memberships.owner.find_by(account_id: owner_account.id)

      patch "/cli/v1/members/#{owner_membership.id}", headers: headers, params: { name: "Hack" }

      expect(response).to have_http_status(:forbidden)
      expect(response.parsed_body["error"]["code"]).to eq("R403-CLIAUTH-002")
    end
  end

  # CYRA-1236 — same rule as the pages: a non-privileged manager cannot remove the owner or a god.
  context "non-privileged actor with members.manage" do
    let(:owner_account) { create(:account) }
    let!(:owner_membership) { create(:membership, account: owner_account, organization:, role: :owner) }
    let!(:god_membership) { create(:membership, account: create(:account, god: true), organization:, role: :admin) }

    before do
      create(:membership, account:, organization:, role: :member)
      Authorization::SetAccountPermissions.call(organization:, account:,
                                                allow_keys: [ "members.manage" ], actor: owner_account)
    end

    it "cannot remove the owner → 403 with the explanation" do
      delete "/cli/v1/members/#{owner_membership.id}", params: { confirm: "1" }, headers: headers

      expect(response).to have_http_status(:forbidden)
      expect(response.parsed_body["error"]["code"]).to eq("R403-CLIAUTH-002")
      expect(response.parsed_body["error"]["message"]).to eq("Only the organization owner or a global administrator can remove this member or change their role.")
      expect(Connections::Membership.exists?(owner_membership.id)).to be(true)
    end

    it "cannot remove a god → 403 with the explanation" do
      delete "/cli/v1/members/#{god_membership.id}", params: { confirm: "1" }, headers: headers

      expect(response).to have_http_status(:forbidden)
      expect(response.parsed_body["error"]["message"]).to eq("Only the organization owner or a global administrator can remove this member or change their role.")
      expect(Connections::Membership.exists?(god_membership.id)).to be(true)
    end

    it "still removes another manager → 204" do
      peer = create(:membership, organization:, role: :admin)

      delete "/cli/v1/members/#{peer.id}", params: { confirm: "1" }, headers: headers

      expect(response).to have_http_status(:no_content)
      expect(Connections::Membership.exists?(peer.id)).to be(false)
    end
  end

  context "owner removing a god" do
    before { create(:membership, account:, organization:, role: :owner) }

    it "→ 204, the god is removed" do
      god_membership = create(:membership, account: create(:account, god: true), organization:, role: :admin)

      delete "/cli/v1/members/#{god_membership.id}", params: { confirm: "1" }, headers: headers

      expect(response).to have_http_status(:no_content)
      expect(Connections::Membership.exists?(god_membership.id)).to be(false)
    end
  end

  context "membro senza members.edit" do
    before { create(:membership, account:, organization:, role: :member) }

    it "update → 403 R403-CLIAUTH-002" do
      target = create(:membership, organization:, role: :member)

      patch "/cli/v1/members/#{target.id}", headers: headers, params: { name: "X" }

      expect(response).to have_http_status(:forbidden)
      expect(response.parsed_body["error"]["code"]).to eq("R403-CLIAUTH-002")
    end

    it "destroy → 403 R403-CLIAUTH-002 (serve members.manage)" do
      target = create(:membership, organization:, role: :member)

      delete "/cli/v1/members/#{target.id}", headers: headers

      expect(response).to have_http_status(:forbidden)
      expect(Connections::Membership.exists?(target.id)).to be(true)
    end
  end

  context "membro senza members.view né members.manage" do
    before { create(:membership, account:, organization:, role: :member) }

    it "index → 403 R403-CLIAUTH-002" do
      get "/cli/v1/members", headers: headers
      expect(response).to have_http_status(:forbidden)
      expect(response.parsed_body["error"]["code"]).to eq("R403-CLIAUTH-002")
    end
  end

  # Allineato al canale Member: la lettura basta members.view (non serve members.manage).
  context "membro con members.view" do
    let(:owner_account) { create(:account) }

    before do
      create(:membership, account:, organization:, role: :member)
      create(:membership, account: owner_account, organization:, role: :owner)
      Authorization::SetAccountPermissions.call(organization:, account:,
                                                allow_keys: [ "members.view" ], actor: owner_account)
    end

    it "index → 200 (lettura consentita da members.view)" do
      get "/cli/v1/members", headers: headers
      expect(response).to have_http_status(:ok)
    end
  end
end
