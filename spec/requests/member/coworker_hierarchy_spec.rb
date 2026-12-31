# frozen_string_literal: true

require "rails_helper"

RSpec.describe "Local coworker hierarchy", type: :request do
  let(:organization) { create(:organization) }
  let(:passphrase) { SecureRandom.hex(16) + "Aa1!" }
  let(:account) { create(:account, password: passphrase, password_confirmation: passphrase) }
  let(:membership) { create(:membership, account:, organization:, role: :owner) }
  let(:team) { Coworkers::Teams::Manage.call(account:, organization:, action: :create, name: "LegalBloom").value }
  let(:project) { create(:project, organization:) }
  let(:lead) { add("Lead") }
  let(:specialist) { add("Specialist") }

  around do |example|
    previous = ENV["COWORKERS_ENABLED"]
    ENV["COWORKERS_ENABLED"] = "true"
    example.run
  ensure
    ENV["COWORKERS_ENABLED"] = previous
  end

  before do
    host! "127.0.0.1"
    membership
    post login_path, params: { email: account.email, password: passphrase }
  end

  def manage(action, **args)
    Coworkers::Teams::Manage.call(account:, organization:, team_id: team.id, action:, **args)
  end

  def add(name)
    manage(:add_role, name:, instructions: "Review", project_ids: [ project.id ]).value
  end

  def change(command, **attributes)
    patch member_coworker_hierarchy_path, params: {
      team_id: team.id, command:, expected_version: team.reload.hierarchy_version, confirm: "1", **attributes
    }
  end

  it "has an empty state and never reveals another team by id" do
    get member_coworker_hierarchy_path
    expect(response.body).to include("hierarchy-empty")
    get member_coworker_hierarchy_path(team_id: SecureRandom.uuid)
    expect(response).to have_http_status(:not_found)
  end

  it "creates teams without a fixed number and lets one stay without projects" do
    get member_coworker_hierarchy_path
    expect(response.body).to include("hierarchy-new-team")
    allow_n_plus_one do
      %w[One Two Three].each { |name| patch member_coworker_hierarchy_path, params: { command: "create", name:, confirm: "1" } }
      expect(flash[:notice]).to eq(I18n.t("member.coworker_hierarchy.saved.create"))
      follow_redirect!
    end
    page = Nokogiri::HTML5(response.body)
    expect(page.at_css("[data-test='hierarchy-projects-panel']").text).to include(I18n.t("member.coworker_hierarchy.no_projects"))
    expect(page.at_css("[data-test='hierarchy-tree']").text).to include("Three")
    expect(Coworkers::Teams::Chart.call(account:, organization:).value.teams.map(&:first)).to eq(%w[One Three Two])
  end

  it "refuses a team without a name or confirmation" do
    allow_n_plus_one do
      [ { name: "Guide" }, { name: [ "Guide" ], confirm: "1" }, { confirm: "1" } ].each do |attributes|
        patch member_coworker_hierarchy_path, params: { command: "create", **attributes }
        expect(response).to have_http_status(:unprocessable_content)
      end
      patch member_coworker_hierarchy_path, params: { command: "create", name: " ", confirm: "1" }
    end
    expect(flash[:alert]).to eq(I18n.t("member.coworker_hierarchy.errors.invalid"))
    expect(Coworkers::Team.where(organization:)).to be_empty
  end

  it "gives a project to a team and takes it back without touching the other one" do
    extra = create(:project, organization:, key: "KEEP")
    hidden = create(:project)
    allow_n_plus_one do
      change("link", project_id: project.id)
      expect(flash[:notice]).to eq(I18n.t("member.coworker_hierarchy.saved.link"))
      change("link", project_id: extra.id)
      change("link", project_id: hidden.id)
      expect(response).to have_http_status(:not_found)
      change("link", project_id: [ project.id ])
      expect(response).to have_http_status(:unprocessable_content)
      specialist
      get member_coworker_hierarchy_path
      expect(response.body).to include("hierarchy-project-#{project.id}", "hierarchy-project-#{extra.id}")
      change("unlink", project_id: project.id)
      get member_coworker_hierarchy_path
    end
    expect(team.links.pluck(:project_id)).to eq([ extra.id ])
    expect(specialist.grants).to be_empty
    expect(response.body).not_to include("hierarchy-project-#{project.id}")
  end

  it "gives a new project to every active role of the team and to nobody else" do
    allow_n_plus_one do
      change("link", project_id: project.id)
      lead
      specialist
      specialist.update!(role_enabled: false)
      outsider = Coworkers::Teams::Manage.call(account:, organization:, action: :create, name: "Other").value
      added = create(:project, organization:, key: "NEW")
      change("link", project_id: added.id)
      expect(lead.projects.reload).to include(added)
      expect(specialist.projects.reload).not_to include(added)
      expect(outsider.projects).to be_empty
      grants = Connections::PuckProject.count
      change("link", project_id: added.id)
      expect(Connections::PuckProject.count).to eq(grants)
    end
  end

  it "only serves local sessions" do
    get member_coworker_hierarchy_path, env: { "REMOTE_ADDR" => "203.0.113.1" }
    expect(response).to have_http_status(:not_found)
  end

  context "with a linked team" do
    before { manage(:link, project_id: project.id) }

    it "refuses an impersonated manager" do
      operator = create(:account, god: true)
      create(:membership, account: operator, organization:, role: :admin)
      sign_in_god(operator)
      start_impersonation_as(operator, account_id: account.id)
      expect(Accounts::Session.exists?(account_id: operator.id, impersonated_account_id: account.id)).to be(true)
      get member_coworker_hierarchy_path
      expect(response).to have_http_status(:not_found)
      change("disable", puck_id: specialist.id)
      expect(response).to have_http_status(:not_found)
      expect(specialist.reload.role_enabled).to be(true)
    end

    it "refuses an otherwise authorized remote runtime" do
      keys = %w[COWORKERS_RUNTIME COWORKERS_ORGANIZATION_ID COWORKERS_ACCOUNT_IDS]
      previous = keys.index_with { |key| ENV[key] }
      ENV.update(keys.zip([ "remote", organization.id, account.id ]).to_h)
      expect(Coworkers.available_to?(account:, organization:)).to be(true)
      get member_coworker_hierarchy_path
      expect(response).to have_http_status(:not_found)
      change("disable", puck_id: specialist.id)
      expect(response).to have_http_status(:not_found)
      expect(specialist.reload.role_enabled).to be(true)
    ensure
      ENV.update(previous)
    end

    it "creates a role and presents the team in both reading orders" do
      change("add_role", name: "Editor", instructions: "Review", project_ids: [ project.id ])
      expect(response).to have_http_status(:see_other)
      follow_redirect!
      expect(response.body).to include("hierarchy-tree", "Editor", project.key, "hierarchy-add")
      expect(team.roles.sole.grants.sole.team_project.project).to eq(project)
      get member_coworker_hierarchy_path(team_id: team.id, view: "list")
      expect(response.body).to include("hierarchy-list", "Editor")
    end

    it "changes the reporting line, refuses a cycle, suspends and restores a role" do
      change("report_to", puck_id: specialist.id, supervisor_id: lead.id)
      expect(Connections::PuckSupervisor.find_by!(puck: specialist).supervisor).to eq(lead)
      change("report_to", puck_id: lead.id, supervisor_id: specialist.id)
      expect(flash[:alert]).to be_present
      expect(Connections::PuckSupervisor.where(puck_id: lead.id)).to be_empty
      change("disable", puck_id: specialist.id, supervisor_id: lead.id)
      expect(specialist.reload.role_enabled).to be(false)
      follow_redirect!
      expect(response.body).to include("hierarchy-enable-#{specialist.id}")
      change("enable", puck_id: specialist.id)
      expect(specialist.reload.role_enabled).to be(true)
    end

    it "names the new contact on the request while leaving the approved executor unchanged" do
      ticket = create(:ticket, :agent_workable, organization:, project:, with_agent_workflow: true, title: "Review footer")
      mandate = { "listed" => true, "project_ids" => [ project.id ] }
      scope = Coworkers::Scope.capture(account:, organization:, puck: specialist, project_id: project.id, mandate:)
      run = specialist.runs.create!(kind: "chat", status: "completed", input: "Review", account:, scope:)
      payload = { ticket_id: ticket.id, project_id: project.id, destination: "puckies", execution_version: 0,
                  expires_at: 1.day.from_now.iso8601 }
      proposal = run.action_proposals.create!(organization:, account:, kind: :start_agent_work, payload:)
      expect(Assistant::Proposals::Confirm.call(proposal:, account:, organization:)).to be_ok
      work = Coworkers::Assignment.find_by!(proposal_id: proposal.id)
      get member_coworker_hierarchy_path
      row = "[data-test='hierarchy-request-#{work.id}']"
      expect(Nokogiri::HTML5(response.body).at_css(row).text).to include(ticket.title, specialist.name)
      change("disable", puck_id: specialist.id, supervisor_id: lead.id)
      follow_redirect!
      expect(Nokogiri::HTML5(response.body).at_css(row).text).to include(ticket.title, lead.name)
      expect(work.reload).to have_attributes(puck_id: specialist.id, responsible_puck_id: lead.id, status: "waiting")
      expect(ticket.reload.execution_claim_id).to be_nil
    end

    it "rejects a stale, unconfirmed, unversioned or unrelated command" do
      change("disable", puck_id: specialist.id, confirm: "0")
      expect(response).to have_http_status(:unprocessable_content)
      change("disable", puck_id: specialist.id, expected_version: nil)
      expect(response).to have_http_status(:unprocessable_content)
      change("disable", puck_id: specialist.id, expected_version: -1)
      expect(flash[:alert]).to be_present
      change("disable", puck_id: specialist.id, supervisor_id: [ lead.id ])
      expect(response).to have_http_status(:unprocessable_content)
      change("add_member", account_id: account.id)
      expect(response).to have_http_status(:unprocessable_content)
      expect(specialist.reload.role_enabled).to be(true)
      expect(team.links).not_to be_empty
    end

    it "requires complete role details and explains a refused change" do
      # Several separate requests: their repeated reads are not one page's N+1.
      allow_n_plus_one do
        [ { project_ids: [] }, { project_ids: [ project.id ], name: [ "x" ] }, { project_ids: [ project.id ], name: "Editor" } ].each do |attributes|
          change("add_role", **attributes)
          expect(response).to have_http_status(:unprocessable_content)
        end
        change("enable")
        expect(response).to have_http_status(:unprocessable_content)
        change("report_to", puck_id: specialist.id)
        expect(response).to have_http_status(:unprocessable_content)
        change("enable", puck_id: SecureRandom.uuid)
        expect(response).to have_http_status(:not_found)
        change("add_role", name: " ", instructions: "Review", project_ids: [ project.id ])
        expect(flash[:alert]).to eq(I18n.t("member.coworker_hierarchy.errors.invalid"))
        lead
        manage(:link, project_id: (extra = create(:project, organization:)).id)
        manage(:grant, puck_id: specialist.id, project_id: extra.id)
        change("report_to", puck_id: specialist.id, supervisor_id: lead.id)
        expect(flash[:alert]).to eq(I18n.t("member.coworker_hierarchy.errors.scope"))
      end
    end

    it "provides a read-only chart to members and refuses direct writes" do
      specialist
      create(:project_membership, account:, project:)
      membership.update!(role: :member)
      get member_coworker_hierarchy_path
      expect(response.body).to include("Specialist")
      expect(response.body).not_to include("hierarchy-add", "hierarchy-edit", "hierarchy-new-team", "hierarchy-link", "hierarchy-unlink")
      change("disable", puck_id: specialist.id)
      expect(specialist.reload.role_enabled).to be(true)
    end
  end
end
