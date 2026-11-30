# frozen_string_literal: true

require "rails_helper"

# A god holds every permission in every organization: the workspace asks for the same second factor as
# Valhalla. No 2FA → enrollment; 2FA on but an unverified session → session ended, back to login (CYRA-1198).
RSpec.describe "Workspace — god second factor", type: :request do
  let(:god) { create(:account, god: true) }
  let(:foreign) { create(:organization, name: "Foreign Org") }
  let(:foreign_project) { create(:project, organization: foreign, name: "ForeignSecretProj") }

  def password_only(account)
    post login_path, params: { email: account.email, password: "Secret123!" }
  end

  describe "a god without the second factor" do
    before { password_only(god) }

    it "is sent to enrollment when switching to someone else's organization, and nothing changes" do
      post member_organization_switches_path, params: { organization_id: foreign.id }

      expect(response).to redirect_to(account_two_factor_path)
      expect(flash[:alert]).to eq(I18n.t("valhalla.two_factor_required"))
      expect(session[:organization_id]).to be_nil
    end

    it "does not see the data of someone else's organization" do
      foreign_project
      post member_organization_switches_path, params: { organization_id: foreign.id }
      get member_projects_path

      expect(response).to redirect_to(account_two_factor_path)
      expect(response.body).not_to include("ForeignSecretProj")
    end

    it "cannot write either" do
      expect { post member_saved_views_path, params: { name: "X", resource_type: "tickets" } }
        .not_to change(SavedView, :count)

      expect(response).to redirect_to(account_two_factor_path)
    end

    it "is sent to enrollment from the home of the area" do
      get root_path
      expect(response).to redirect_to(account_two_factor_path)

      get member_home_path
      expect(response).to redirect_to(account_two_factor_path)
    end

    it "is sent to enrollment, not inside, when the organization is suspended" do
      foreign.update!(suspended_at: Time.current)

      get root_path

      expect(response).to redirect_to(account_two_factor_path)
    end

    it "is sent to enrollment when no organization exists" do
      expect(Organizations::Organization.count).to eq(0)

      get member_projects_path

      expect(response).to redirect_to(account_two_factor_path)
    end

    it "can still reach enrollment and sign out" do
      get account_two_factor_path
      expect(response).to have_http_status(:ok)

      delete logout_path
      expect(response).to redirect_to(login_path)
    end

    it "gets back in with the same session once 2FA is turned on" do
      foreign
      get setup_account_two_factor_path # provisions the secret
      post enable_account_two_factor_path, params: { code: current_totp(god.reload), password: "Secret123!" }
      expect(god.reload).to be_otp_enabled

      get member_projects_path
      expect(response).to have_http_status(:ok)
    end
  end

  describe "a god with 2FA on but a session that never passed it" do
    before do
      password_only(god)
      enable_two_factor!(god) # turned on elsewhere: this session did not pass the second factor
    end

    it "loses the session and goes back to login" do
      expect { get member_projects_path }.to change(god.sessions, :count).by(-1)

      expect(response).to redirect_to(login_path)
      expect(flash[:alert]).to eq(I18n.t("valhalla.two_factor_reverify"))
    end

    it "is stopped on the organization switch" do
      post member_organization_switches_path, params: { organization_id: foreign.id }

      expect(response).to redirect_to(login_path)
      expect(session[:organization_id]).to be_nil
    end

    it "is stopped on the home of the area" do
      expect { get root_path }.to change(god.sessions, :count).by(-1)

      expect(response).to redirect_to(login_path)
    end
  end

  # The role is read on every request: a promotion does not carry a password-only global access.
  describe "an account promoted to god while signed in" do
    let(:account) { create(:account) }

    before { create(:membership, account:, organization: foreign, role: :member) }

    it "must turn on the second factor from the next request" do
      password_only(account)
      get member_projects_path
      expect(response).to have_http_status(:ok)

      account.update!(god: true)

      get member_projects_path
      expect(response).to redirect_to(account_two_factor_path)
    end
  end

  describe "a god who passed the second factor" do
    before { sign_in_god(god) }

    it "switches organization and opens its pages as before" do
      foreign_project
      post member_organization_switches_path, params: { organization_id: foreign.id }
      expect(response).to redirect_to(root_path)

      get member_projects_path
      expect(response).to have_http_status(:ok)
      expect(response.body).to include("ForeignSecretProj")

      get root_path
      expect(response).to have_http_status(:ok)
    end

    it "works in the area while impersonating and can always leave" do
      target = create(:account)
      create(:membership, account: target, organization: foreign, role: :owner)
      start_impersonation_as(god, account_id: target.id)

      get member_projects_path
      expect(response).to have_http_status(:ok)

      delete impersonation_path
      expect(response).to redirect_to(valhalla_root_path)
    end
  end

  describe "a regular user without the second factor" do
    let(:account) { create(:account) }

    before do
      create(:membership, account:, organization: foreign, role: :owner)
      foreign_project
      password_only(account)
    end

    it "opens the area as before" do
      get root_path
      expect(response).to have_http_status(:ok)

      get member_projects_path
      expect(response).to have_http_status(:ok)
      expect(response.body).to include("ForeignSecretProj")
    end
  end

  # A 404 outside the area wears the member shell (menu, counts): an unverified god keeps it plain.
  describe "error page" do
    around do |example|
      config = Rails.application.env_config
      original = config.values_at("action_dispatch.show_exceptions", "action_dispatch.show_detailed_exceptions")
      config["action_dispatch.show_exceptions"] = :all
      config["action_dispatch.show_detailed_exceptions"] = false
      example.run
      config["action_dispatch.show_exceptions"], config["action_dispatch.show_detailed_exceptions"] = original
    end

    it "hides the area shell from a god without the second factor" do
      foreign
      password_only(god)

      get "/this-does-not-exist"

      expect(response).to have_http_status(:not_found)
      expect(response.body).not_to include('id="member-sidebar"')
    end

    it "sends a god without the second factor to enrollment from a missing page inside the area" do
      foreign
      password_only(god)

      get "/member/this-does-not-exist"

      expect(response).to redirect_to(account_two_factor_path)
    end

    it "keeps the full page for a god who passed the second factor" do
      foreign
      sign_in_god(god)

      get "/this-does-not-exist"

      expect(response).to have_http_status(:not_found)
      expect(response.body).to include('id="member-sidebar"')
    end
  end
end
