# frozen_string_literal: true

require "rails_helper"

RSpec.describe "Member::ProjectSettings", type: :request do
  let(:org) { create(:organization) }
  let(:owner) { create(:account) }
  let!(:owner_m) { create(:membership, account: owner, organization: org, role: :owner) }
  let(:project) { create(:project, organization: org) }

  def sign_in(account)
    post login_path, params: { email: account.email, password: "Secret123!" }
  end

  describe "GET show (tab Settings)" do
    it "owner → 200 con il campo retention e l'effettiva" do
      sign_in(owner)
      get member_project_settings_path(project)
      expect(response).to have_http_status(:ok)
      expect(response.body).to include("logs-retention-days")
      expect(response.body).to include("project-settings-effective")
    end

    it "member non assegnato → 404 (progetto non visibile, anti-BOLA)" do
      member = create(:account)
      create(:membership, account: member, organization: org, role: :member)
      sign_in(member)
      get member_project_settings_path(project)
      expect(response).to have_http_status(:not_found)
    end

    it "owner → mostra la select dell'assegnatario di default dei ticket" do
      sign_in(owner)
      get member_project_settings_path(project)
      expect(response.body).to include("project-default-assignee")
    end

    # CYRA-341 — la soglia che colora le durate non era scritta da nessuna parte: ora si legge e si cambia.
    it "owner → mostra i campi delle soglie di durata con quelle in vigore" do
      sign_in(owner)
      get member_project_settings_path(project)

      expect(response.body).to include("performance-fast-ms")
      expect(response.body).to include("performance-slow-ms")
      expect(response.body).to include("project-settings-thresholds-effective")
    end

    it "owner → mostra il campo origin allowlist del public ingest (CYRA-109)" do
      sign_in(owner)
      get member_project_settings_path(project)
      expect(response.body).to include("project-allowed-origins")
    end

    # CYRA-376 — la registrazione delle sessioni si accende per progetto, ma l'interruttore non
    # esisteva in nessuna schermata: la funzione si poteva solo scoprire e non attivare.
    it "sui progetti con una piattaforma web mostra l'interruttore delle registrazioni" do
      project.platforms << create(:platform, organization: org, supports_session_replay: true)
      sign_in(owner)
      get member_project_settings_path(project)

      expect(response.body).to include("project-session-replay-toggle")
    end

    it "senza piattaforma web l'interruttore non compare: non avrebbe effetto" do
      sign_in(owner)
      get member_project_settings_path(project)

      expect(response.body).not_to include("project-session-replay-toggle")
    end

    # CYRA-563 — la pagina è lunga tre schermate e il Salva stava solo in cima: chi compilava
    # l'ultimo campo doveva risalire due schermate per trovarlo. E gli interruttori, che invece
    # si salvano da soli, erano identici a occhio ai campi che il Salva aspettano.
    describe "i due modi di salvare si distinguono (CYRA-563)" do
      def page_doc
        sign_in(owner)
        get member_project_settings_path(project)
        Nokogiri::HTML(response.body)
      end

      # Each panel is shown on its own (the side menu switches them), so each one carries its own form
      # and its own Save in the panel header: no shared bar that saves fields the person cannot see.
      %w[ingest tickets retention thresholds].each do |anchor|
        it "the #{anchor} panel is its own form, with a Save in its header" do
          form = page_doc.at_css("[data-test='project-settings-form-#{anchor}']")

          expect(form).to be_present
          expect(form.at_css("##{anchor}")).to be_present
          submit = form.at_css("##{anchor} [data-test='project-settings-submit-#{anchor}']")
          expect(submit).to be_present
          expect(submit["type"]).to eq("submit")
          expect(form.at_css("input[type='hidden'][name='section'][value='#{anchor}']")).to be_present
        end
      end

      it "there is no shared save bar any more" do
        expect(page_doc.at_css("[data-test='project-settings-save-bar']")).to be_nil
      end

      it "the side menu switches one panel at a time, each panel named after its anchor" do
        doc = page_doc
        container = doc.at_css("[data-controller~='section-panels']")
        anchors = container.css("[data-section-panels-target='panel']").map { |node| node["data-anchor"] }
        links = doc.css("[data-test='project-settings-nav'] a").map { |a| a["href"].delete_prefix("#") }

        expect(anchors).to eq(links)
      end

      it "la card delle funzionalità dichiara che gli interruttori si applicano subito" do
        avviso = page_doc.at_css("[data-test='project-features-hint']")

        expect(avviso).to be_present
        expect(avviso.text).to include(I18n.t("member.project_settings.features_hint"))
      end

      it "gli interruttori restano fuori dal form: il Salva non li riguarda" do
        doc = page_doc

        expect(doc.at_css("[data-test='project-features']")).to be_present
        expect(doc.at_css("form [data-test='project-features']")).to be_nil
      end

      # CYRA-856 — gli interruttori partono dallo stato del progetto: se aria-checked non lo
      # seguisse, la pagina mostrerebbe spento ciò che è acceso (e un lettore di schermo pure).
      it "i tre interruttori partono spenti quando il progetto li ha spenti" do
        project.update!(quick_bug_report_enabled: false, analytics_enabled: false,
                        secret_approval_enabled: false)
        doc = page_doc

        expect(doc.at_css("[data-test='project-roadmap-toggle']")).to be_nil
        %w[quick-bug-report analytics secret-approval].each do |interruttore|
          nodo = doc.at_css("button[data-test='project-#{interruttore}-toggle']")
          expect(nodo["role"]).to eq("switch")
          expect(nodo["aria-checked"]).to eq("false")
        end
      end

      it "riflette lo stato invertito dei flag" do
        project.update!(quick_bug_report_enabled: true, analytics_enabled: true,
                        secret_approval_enabled: true)
        doc = page_doc

        %w[quick-bug-report analytics secret-approval].each do |interruttore|
          expect(doc.at_css("button[data-test='project-#{interruttore}-toggle']")["aria-checked"]).to eq("true")
        end
      end
    end
  end

  describe "PATCH update" do
    before { sign_in(owner) }

    it "salva l'override per-progetto" do
      patch member_project_settings_path(project), params: { logs_retention_days: 7 }
      expect(response).to redirect_to(member_project_settings_path(project))
      expect(project.reload.logs_retention_days).to eq(7)
    end

    it "un valore blank azzera l'override (eredita)" do
      project.update!(logs_retention_days: 7)
      patch member_project_settings_path(project), params: { logs_retention_days: "" }
      expect(project.reload.logs_retention_days).to be_nil
    end

    it "rifiuta un valore fuori da 1..365 → 422" do
      patch member_project_settings_path(project), params: { logs_retention_days: 0 }
      expect(response).to have_http_status(:unprocessable_content)
    end

    it "salva gli override per-progetto errori/performance/uptime (CYRA-159)" do
      patch member_project_settings_path(project),
            params: { errors_retention_days: 90, performance_retention_days: 60, uptime_retention_days: 365 }
      expect(response).to redirect_to(member_project_settings_path(project))
      project.reload
      expect(project.errors_retention_days).to eq(90)
      expect(project.performance_retention_days).to eq(60)
      expect(project.uptime_retention_days).to eq(365)
    end

    it "rifiuta uptime fuori da 1..730 → 422" do
      patch member_project_settings_path(project), params: { uptime_retention_days: 999 }
      expect(response).to have_http_status(:unprocessable_content)
    end

    # CYRA-1291 — the check on the files a delivery really changed: off, dry run or on.
    it "saves the delivery check mode and returns to its panel" do
      patch member_project_settings_path(project), params: { delivery_scope_check: "dry_run", section: "delivery" }

      expect(response).to redirect_to(member_project_settings_path(project, section: "delivery"))
      expect(project.reload.delivery_scope_check_mode).to eq("dry_run")
    end

    it "refuses a delivery check mode that does not exist" do
      patch member_project_settings_path(project), params: { delivery_scope_check: "always", section: "delivery" }

      expect(response).to have_http_status(:unprocessable_content)
      expect(project.reload.delivery_scope_check_mode).to eq("off")
    end

    # CYRA-1293 — the triage's risk as the floor under the supporter's score: off, dry run or on.
    it "saves the triage risk rule and returns to the supporter panel" do
      patch member_project_settings_path(project), params: { triage_risk_floor: "on", section: "supporter" }

      expect(response).to redirect_to(member_project_settings_path(project, section: "supporter"))
      expect(project.reload.triage_risk_floor_mode).to eq("on")
    end

    it "refuses a triage risk rule that does not exist" do
      patch member_project_settings_path(project), params: { triage_risk_floor: "sometimes", section: "supporter" }

      expect(response).to have_http_status(:unprocessable_content)
    end

    # CYRA-1294 — staging counts as verified only after its trial release went through.
    it "switches the staging release proof on and off" do
      patch member_project_settings_path(project), params: { staging_deploy_proof: "1", section: "production" }
      expect(project.reload).to be_staging_deploy_proof

      patch member_project_settings_path(project), params: { staging_deploy_proof: "0", section: "production" }
      expect(project.reload).not_to be_staging_deploy_proof
    end

    # CYRA-1300 — the fast lane for small low-risk plans.
    it "saves the fast lane mode and refuses an unknown one" do
      patch member_project_settings_path(project), params: { fast_lane: "dry_run", section: "delivery" }
      expect(project.reload.fast_lane_mode).to eq("dry_run")

      patch member_project_settings_path(project), params: { fast_lane: "sometimes", section: "delivery" }
      expect(project.reload.fast_lane_mode).to eq("dry_run")

      patch member_project_settings_path(project), params: { fast_lane: "code_first", section: "delivery" }
      expect(project.reload.fast_lane_mode).to eq("code_first")
    end

    # CYRA-1301 — the engine for triage and releases.
    it "saves the engine for the light phases, clears it and refuses an unknown one" do
      patch member_project_settings_path(project), params: { light_phase_engine: "claude:claude-sonnet-5-5", section: "delivery" }
      expect(project.reload.light_phase_engine).to eq("claude:claude-sonnet-5-5")

      patch member_project_settings_path(project), params: { light_phase_engine: "claude:made-up", section: "delivery" }
      expect(project.reload.light_phase_engine).to eq("claude:claude-sonnet-5-5")

      patch member_project_settings_path(project), params: { light_phase_engine: "", section: "delivery" }
      expect(project.reload.light_phase_engine).to be_nil
    end

    # CYRA-1299 — strict caps for the supporter and the planner.
    it "switches the strict caps on and off" do
      patch member_project_settings_path(project), params: { strict_caps: "1", section: "supporter" }
      expect(project.reload).to be_strict_caps

      patch member_project_settings_path(project), params: { strict_caps: "0", section: "supporter" }
      expect(project.reload).not_to be_strict_caps
    end

    # CYRA-1295 — a new open error born in the live release holds the next production release.
    it "switches the watch after the release on and off" do
      patch member_project_settings_path(project), params: { production_watch: "1", section: "production" }
      expect(project.reload).to be_production_watch

      patch member_project_settings_path(project), params: { production_watch: "0", section: "production" }
      expect(project.reload).not_to be_production_watch
    end

    # CYRA-1303 — the test account of the project: link and user on the project, password in the vault.
    describe "the test access" do
      def declare_staging
        create(:environment, organization: org, code: "staging", label: "Staging").tap { |environment| project.environments << environment }
      end

      it "saves the link and the user, and stores the password in the staging vault without showing it" do
        staging = declare_staging

        patch member_project_settings_path(project), params: {
          test_access_url: "https://staging.example.com/login", test_access_username: "tester@example.com",
          test_access_password: "S3cret-pass", section: "test"
        }

        expect(response).to redirect_to(member_project_settings_path(project, section: "test"))
        expect(project.reload).to have_attributes(test_access_url: "https://staging.example.com/login",
                                                  test_access_username: "tester@example.com")
        expect(project.preferences.to_json).not_to include("S3cret-pass")
        expect(project.secret_variables.find_by!(environment: staging, name: "TEST_ACCESS_PASSWORD").value).to eq("S3cret-pass")

        get member_project_settings_path(project)
        expect(response.body).to include("tester@example.com")
        expect(response.body).not_to include("S3cret-pass")
        expect(response.body).to include(I18n.t("member.project_settings.test_access_password_set"))
      end

      # CYAU-329 — the Tester is chosen per project: off, dry run or on.
      it "saves the Tester mode and refuses a value outside the three" do
        patch member_project_settings_path(project), params: { tester: "dry_run", section: "test" }
        expect(project.reload.tester_mode).to eq("dry_run")

        get member_project_settings_path(project)
        expect(response.body).to include("project-tester-mode")

        patch member_project_settings_path(project), params: { tester: "always", section: "test" }
        expect(project.reload.tester_mode).to eq("dry_run")
      end

      # CYRA-1304 — a project with staging and no page to sign in to opts out of the test account.
      it "stops asking for the test account once the project declares it has no sign-in to try" do
        declare_staging
        get member_project_settings_path(project)
        expect(response.body).to include("project-test-access-required")

        patch member_project_settings_path(project), params: { test_access_not_needed: "1", section: "test" }
        expect(project.reload).to be_test_access_not_needed

        get member_project_settings_path(project)
        expect(response.body).not_to include("project-test-access-required")
        expect(response.body).to include("project-test-access-not-needed")

        patch member_project_settings_path(project), params: { test_access_not_needed: "0", section: "test" }
        expect(project.reload).not_to be_test_access_not_needed
      end

      # CYRA-1304 — the section says when automatic work is stopped for lack of the test account.
      it "says automatic work is stopped while a project with staging has no test account" do
        get member_project_settings_path(project)
        expect(response.body).not_to include("project-test-access-required")
        expect(response.body).to include("project-test-access-optional")

        declare_staging
        get member_project_settings_path(project)
        expect(response.body).to include("project-test-access-required")

        patch member_project_settings_path(project), params: {
          test_access_url: "https://staging.example.com/login", test_access_username: "tester@example.com",
          test_access_password: "S3cret-pass", section: "test"
        }
        get member_project_settings_path(project)
        expect(response.body).not_to include("project-test-access-required")
      end

      it "keeps the stored password when the field is left blank" do
        declare_staging
        patch member_project_settings_path(project), params: { test_access_password: "S3cret-pass", section: "test" }

        patch member_project_settings_path(project), params: { test_access_username: "other@example.com", test_access_password: "", section: "test" }

        expect(project.reload.test_access_username).to eq("other@example.com")
        expect(project.secret_variables.find_by!(name: "TEST_ACCESS_PASSWORD").value).to eq("S3cret-pass")
      end

      it "refuses the password, and says why, when the project has no staging environment" do
        patch member_project_settings_path(project), params: { test_access_password: "S3cret-pass", section: "test" }

        expect(response).to have_http_status(:unprocessable_content)
        expect(response.body).to include(I18n.t("member.project_settings.test_access_password_no_staging"))
        expect(response.body).not_to include("S3cret-pass")
        expect(project.secret_variables.count).to eq(0)
      end

      it "refuses the password from who can edit the project but not manage its secrets" do
        declare_staging
        editor = create(:account)
        create(:membership, account: editor, organization: org, role: :member)
        create(:project_membership, account: editor, project:)
        role = create(:role, organization: org, name: "Editor")
        create(:role_permission, role:, permission_key: "projects.edit")
        create(:account_role, account: editor, organization: org, role:)
        sign_in(editor)

        patch member_project_settings_path(project), params: { test_access_password: "S3cret-pass", section: "test" }

        expect(response).to have_http_status(:unprocessable_content)
        expect(response.body).to include(CGI.escapeHTML(I18n.t("member.project_settings.test_access_password_forbidden")))
        expect(project.secret_variables.count).to eq(0)
      end

      it "refuses a link that is not a web address" do
        patch member_project_settings_path(project), params: { test_access_url: "javascript:alert(1)", section: "test" }

        expect(response).to have_http_status(:unprocessable_content)
        expect(project.reload.test_access_url).to be_nil
      end
    end

    # CYRA-1302 — a plan with a proof in a browser waits for a person before production.
    it "switches the go-ahead for the proofs in a browser on and off" do
      patch member_project_settings_path(project), params: { browser_proof_go_ahead: "1", section: "production" }
      expect(project.reload).to be_browser_proof_go_ahead
      expect(Projects::Project.browser_proof_go_ahead).to include(project)

      patch member_project_settings_path(project), params: { browser_proof_go_ahead: "0", section: "production" }
      expect(project.reload).not_to be_browser_proof_go_ahead
      expect(Projects::Project.browser_proof_go_ahead).not_to include(project)
    end

    it "switches the production release without an AI session on and off" do
      expect(project).not_to be_scripted_release

      patch member_project_settings_path(project), params: { scripted_release: "1", section: "delivery" }
      expect(project.reload).to be_scripted_release

      patch member_project_settings_path(project), params: { scripted_release: "0", section: "delivery" }
      expect(project.reload).not_to be_scripted_release
    end

    # CYRA-1000 — the wait before production: 0..72 whole hours, blank inherits, 0 stays 0.
    it "saves the wait before production, including 0" do
      patch member_project_settings_path(project), params: { production_hold_hours: "0", section: "production" }
      expect(response).to redirect_to(member_project_settings_path(project, section: "production"))
      expect(project.reload.production_hold_hours).to eq(0)

      patch member_project_settings_path(project), params: { production_hold_hours: "" }
      expect(project.reload.production_hold_hours).to be_nil
    end

    # One request per example: Prosopite reads a second request in the same example as an N+1.
    %w[73 1.5].each do |value|
      it "refuses #{value} hours with a clear message" do
        patch member_project_settings_path(project), params: { production_hold_hours: value, section: "production" }
        expect(response).to have_http_status(:unprocessable_content)
        expect(response.body).to include(CGI.escapeHTML(I18n.t("errors.messages.production_hold_hours")))
        expect(project.reload.production_hold_hours).to be_nil
      end
    end

    it "BOLA: progetto di un'altra org → 404" do
      foreign = create(:project)
      patch member_project_settings_path(foreign), params: { logs_retention_days: 7 }
      expect(response).to have_http_status(:not_found)
    end

    # CYRA-341 — le soglie che colorano le durate diventano un'impostazione del progetto.
    it "salva le soglie di durata del progetto" do
      patch member_project_settings_path(project),
            params: { performance_fast_ms: 80, performance_slow_ms: 900 }

      expect(response).to redirect_to(member_project_settings_path(project))
      project.reload
      expect(project.performance_fast_ms).to eq(80)
      expect(project.performance_slow_ms).to eq(900)
    end

    it "una soglia blank torna al valore di sistema" do
      project.update!(performance_fast_ms: 80, performance_slow_ms: 900)

      patch member_project_settings_path(project),
            params: { performance_fast_ms: "", performance_slow_ms: "" }

      project.reload
      expect(project.performance_fast_ms).to be_nil
      expect(Metrics::Thresholds.for(project)).to eq(fast: Metrics::Group::FAST_MS, slow: Metrics::Group::MEDIUM_MS)
    end

    it "rifiuta una soglia veloce oltre quella lenta → 422" do
      patch member_project_settings_path(project),
            params: { performance_fast_ms: 900, performance_slow_ms: 300 }

      expect(response).to have_http_status(:unprocessable_content)
      expect(project.reload.performance_fast_ms).to be_nil
    end

    it "rifiuta una soglia non positiva → 422" do
      patch member_project_settings_path(project), params: { performance_slow_ms: 0 }

      expect(response).to have_http_status(:unprocessable_content)
    end

    it "salva l'assegnatario di default dei ticket" do
      assignee = create(:account)
      create(:membership, account: assignee, organization: org, role: :member)
      patch member_project_settings_path(project), params: { default_assignee_id: assignee.id }
      expect(response).to redirect_to(member_project_settings_path(project))
      expect(project.reload.default_assignee).to eq(assignee)
    end

    it "un default_assignee blank azzera l'assegnatario di default (eredita)" do
      assignee = create(:account)
      create(:membership, account: assignee, organization: org, role: :member)
      project.update!(default_assignee: assignee)
      patch member_project_settings_path(project), params: { default_assignee_id: "" }
      expect(project.reload.default_assignee).to be_nil
    end

    it "rifiuta un default_assignee non membro dell'org → 422" do
      outsider = create(:account)
      patch member_project_settings_path(project), params: { default_assignee_id: outsider.id }
      expect(response).to have_http_status(:unprocessable_content)
      expect(project.reload.default_assignee).to be_nil
    end

    it "salva l'origin allowlist del public ingest (una origine per riga, CYRA-109)" do
      patch member_project_settings_path(project),
            params: { allowed_origins: "https://app.example\nhttps://www.example.com" }
      expect(response).to redirect_to(member_project_settings_path(project))
      expect(project.reload.allowed_origins).to eq(%w[https://app.example https://www.example.com])
    end

    it "un'allowlist blank azzera il vincolo di provenienza" do
      project.update!(allowed_origins: [ "https://app.example" ])
      patch member_project_settings_path(project), params: { allowed_origins: "" }
      expect(project.reload.allowed_origins).to eq([])
    end

    it "rifiuta un'origine malformata → 422, nessuna modifica" do
      patch member_project_settings_path(project), params: { allowed_origins: "non-un-origine" }
      expect(response).to have_http_status(:unprocessable_content)
      expect(project.reload.allowed_origins).to eq([])
    end

    it "saves the project's daily data limit (CYRA-1249)" do
      patch member_project_settings_path(project), params: { daily_ingest_limit_mb: "750", section: "ingest" }
      expect(response).to redirect_to(member_project_settings_path(project, section: "ingest"))
      expect(project.reload.daily_ingest_limit_mb).to eq(750)
    end

    it "shows the daily data limit in force in the ingest section (CYRA-1249)" do
      get member_project_settings_path(project)
      expect(response.body).to include('data-test="project-daily-ingest-limit"')
      expect(response.body).to include(Ingest::DailyVolume::DEFAULT_LIMIT_MB.to_s)
    end
  end

  describe "gate projects.edit (visibile ma senza permesso)" do
    it "does not let a visible member enable automatic approval" do
      member = create(:account)
      create(:membership, account: member, organization: org, role: :member)
      create(:project_membership, account: member, project:)
      project.update!(auto_go_ahead_enabled: false)
      sign_in(member)

      patch member_project_settings_path(project), params: { auto_go_ahead_enabled: "1" }, as: :json

      expect(project.reload.auto_go_ahead_enabled).to be(false)
      expect(response).not_to have_http_status(:no_content)
    end

    it "cannot enable automatic approval for another organization" do
      other_project = create(:project, organization: create(:organization), auto_go_ahead_enabled: false)
      sign_in(owner)

      patch member_project_settings_path(other_project), params: { auto_go_ahead_enabled: "1" }, as: :json

      expect(response).to have_http_status(:not_found)
      expect(other_project.reload.auto_go_ahead_enabled).to be(false)
    end

    it "member assegnato al progetto ma senza projects.edit → bloccato, nessuna modifica" do
      member = create(:account)
      create(:membership, account: member, organization: org, role: :member)
      create(:project_membership, account: member, project: project) # lo VEDE (scoping ok)
      sign_in(member)

      patch member_project_settings_path(project), params: { logs_retention_days: 9 }

      expect(response).to redirect_to(root_path) # gate require_permission!, non 404
      expect(project.reload.logs_retention_days).to be_nil
    end
  end

  # Switch auto-save (fetch PATCH dal controller Stimulus ui--switch): formato JSON → 204, niente redirect.
  describe "PATCH update — switch funzionalità (JSON)" do
    before { sign_in(owner) }

    it "quick_bug_report_enabled '1' → 204 e attiva il flag" do
      project.update!(quick_bug_report_enabled: false)
      patch member_project_settings_path(project), params: { quick_bug_report_enabled: "1" }, as: :json
      expect(response).to have_http_status(:no_content)
      expect(project.reload.quick_bug_report_enabled?).to be(true)
    end

    it "analytics_enabled '1' → 204 e attiva la raccolta analytics" do
      expect(project.analytics_enabled?).to be(false) # default opt-in
      patch member_project_settings_path(project), params: { analytics_enabled: "1" }, as: :json
      expect(response).to have_http_status(:no_content)
      expect(project.reload.analytics_enabled?).to be(true)
    end

    it "switches the help desk on for the project (CYRA-940)" do
      patch member_project_settings_path(project), params: { helpdesk_enabled: "1" }, as: :json
      expect(project.reload.helpdesk_enabled?).to be(true)
    end

    it "analytics_enabled '0' → 204 e disattiva la raccolta analytics" do
      project.update!(analytics_enabled: true)
      patch member_project_settings_path(project), params: { analytics_enabled: "0" }, as: :json
      expect(response).to have_http_status(:no_content)
      expect(project.reload.analytics_enabled?).to be(false)
    end

    # CYRA-376 — l'interruttore è la strada che l'invito nella pagina delle sessioni promette.
    it "session_replay_enabled '1' → 204 e accende la registrazione delle sessioni" do
      expect(project.session_replay_enabled?).to be(false) # default opt-in
      patch member_project_settings_path(project), params: { session_replay_enabled: "1" }, as: :json
      expect(response).to have_http_status(:no_content)
      expect(project.reload.session_replay_enabled?).to be(true)
    end

    it "session_replay_enabled '0' → 204 e spegne la registrazione delle sessioni" do
      project.update!(session_replay_enabled: true)
      patch member_project_settings_path(project), params: { session_replay_enabled: "0" }, as: :json
      expect(response).to have_http_status(:no_content)
      expect(project.reload.session_replay_enabled?).to be(false)
    end

    it "secret_approval_enabled '1' → 204 e attiva l'approvazione in due (CYRA-138)" do
      project.update!(secret_approval_enabled: false)
      patch member_project_settings_path(project), params: { secret_approval_enabled: "1" }, as: :json
      expect(response).to have_http_status(:no_content)
      expect(project.reload.secret_approval_enabled?).to be(true)
    end

    it "secret_approval_enabled '0' → 204 e disattiva l'approvazione in due" do
      project.update!(secret_approval_enabled: true)
      patch member_project_settings_path(project), params: { secret_approval_enabled: "0" }, as: :json
      expect(response).to have_http_status(:no_content)
      expect(project.reload.secret_approval_enabled?).to be(false)
    end

    it "toggle ripetuto on→off→on resta coerente (confine stato)" do
      project.update!(quick_bug_report_enabled: false)
      patch member_project_settings_path(project), params: { quick_bug_report_enabled: "1" }, as: :json
      expect(project.reload.quick_bug_report_enabled?).to be(true)
      patch member_project_settings_path(project), params: { quick_bug_report_enabled: "0" }, as: :json
      expect(project.reload.quick_bug_report_enabled?).to be(false)
      patch member_project_settings_path(project), params: { quick_bug_report_enabled: "1" }, as: :json
      expect(project.reload.quick_bug_report_enabled?).to be(true)
    end

    it "un solo flag nel body non tocca l'altro" do
      project.update!(analytics_enabled: true, quick_bug_report_enabled: false)
      patch member_project_settings_path(project), params: { quick_bug_report_enabled: "1" }, as: :json
      expect(project.reload.quick_bug_report_enabled?).to be(true)
      expect(project.analytics_enabled?).to be(true) # invariato
    end

    it "persiste anche se il progetto ha un campo non correlato invalido (record legacy)" do
      project.update_columns(key: "TOOLONG", quick_bug_report_enabled: false) # forza stato invalido (key max 4) bypassando la validazione
      expect(project.reload).not_to be_valid

      patch member_project_settings_path(project), params: { quick_bug_report_enabled: "1" }, as: :json

      expect(response).to have_http_status(:no_content)
      expect(project.reload.quick_bug_report_enabled?).to be(true)
    end

    it "body senza un flag conosciuto → 422 (niente da togglare)" do
      patch member_project_settings_path(project), params: { pippo: "1" }, as: :json
      expect(response).to have_http_status(:unprocessable_content)
    end

    it "BOLA: toggle su progetto di un'altra org → 404" do
      foreign = create(:project)
      patch member_project_settings_path(foreign), params: { quick_bug_report_enabled: "1" }, as: :json
      expect(response).to have_http_status(:not_found)
    end

    it "senza projects.edit il toggle non modifica nulla" do
      member = create(:account)
      create(:membership, account: member, organization: org, role: :member)
      create(:project_membership, account: member, project: project)
      project.update!(quick_bug_report_enabled: false)
      sign_in(member)

      patch member_project_settings_path(project), params: { quick_bug_report_enabled: "1" }, as: :json

      expect(project.reload.quick_bug_report_enabled?).to be(false)
    end
  end

  describe "saving one panel returns to that panel" do
    it "redirects back to the panel that was saved" do
      sign_in(owner)
      patch member_project_settings_path(project), params: { logs_retention_days: 7, section: "retention" }

      expect(response).to redirect_to(member_project_settings_path(project, section: "retention"))
    end

    it "ignores a section that is not a panel of the page" do
      sign_in(owner)
      patch member_project_settings_path(project), params: { logs_retention_days: 7, section: "evil" }

      expect(response).to redirect_to(member_project_settings_path(project))
    end

    it "the page it lands on opens that panel" do
      sign_in(owner)
      get member_project_settings_path(project, section: "retention")

      container = Nokogiri::HTML(response.body).at_css("[data-controller~='section-panels']")
      expect(container["data-section-panels-initial-value"]).to eq("retention")
    end

    it "an invalid save opens the same panel again, with its error" do
      sign_in(owner)
      patch member_project_settings_path(project), params: { logs_retention_days: 0, section: "retention" }

      expect(response).to have_http_status(:unprocessable_content)
      container = Nokogiri::HTML(response.body).at_css("[data-controller~='section-panels']")
      expect(container["data-section-panels-initial-value"]).to eq("retention")
    end
  end
  # CYRA-1325 — the supporter starts switched on; the project adds its own reserved topics.
  describe "supporter" do
    before { sign_in(owner) }

    it "shows the switch, on, and the reserved topics field" do
      get member_project_settings_path(project)
      expect(response.body).to include('data-test="project-supporter-toggle"', 'data-test="project-supporter-reserved-topics"')
      expect(project.supporter_enabled).to be(true)
    end

    it "switches the supporter off, and on again, by itself" do
      patch member_project_settings_path(project), params: { supporter_enabled: "0" }, as: :json
      expect(response).to have_http_status(:no_content)
      expect(project.reload.supporter_enabled).to be(false)

      patch member_project_settings_path(project), params: { supporter_enabled: "1" }, as: :json
      expect(project.reload.supporter_enabled).to be(true)
    end

    # CYRA-1219 — the automatic go-ahead has its own switch. CYRA-1383 — born on; here a project that has it off.
    it "shows the automatic go-ahead switch, off, and switches it on by itself" do
      project.update!(auto_go_ahead_enabled: false)
      get member_project_settings_path(project)
      expect(response.body).to include('data-test="project-auto-go-ahead-toggle"')
      expect(project.auto_go_ahead_enabled).to be(false)

      patch member_project_settings_path(project), params: { auto_go_ahead_enabled: "1" }, as: :json
      expect(response).to have_http_status(:no_content)
      expect(project.reload.auto_go_ahead_enabled).to be(true)
      expect(project.supporter_enabled).to be(true)
    end

    it "saves the project's reserved topics and returns to the supporter panel" do
      patch member_project_settings_path(project), params: { section: "supporter", supporter_reserved_topics: " PayPal \napp/services/billing/" }
      expect(response).to redirect_to(member_project_settings_path(project, section: "supporter"))
      expect(project.reload.supporter_reserved_topic_list).to eq(%w[paypal app/services/billing/])
    end

    # CYRA-1221 — the second list sits next to the first and saves with it.
    it "saves the project's topics with extra proof next to the reserved ones" do
      get member_project_settings_path(project, section: "supporter")
      expect(response.body).to include('data-test="project-supporter-guarded-topics"')

      patch member_project_settings_path(project),
            params: { section: "supporter", supporter_reserved_topics: "paypal", supporter_guarded_topics: " Analytics \napp/services/exports/" }

      expect(project.reload).to have_attributes(supporter_reserved_topic_list: %w[paypal],
                                                supporter_guarded_topic_list: %w[analytics app/services/exports/])
    end
  end
end
