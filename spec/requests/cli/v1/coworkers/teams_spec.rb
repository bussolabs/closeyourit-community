# frozen_string_literal: true

require "rails_helper"

RSpec.describe "Local coworker teams", type: :request do
  let(:organization) { create(:organization) }
  let(:owner) { create(:membership, organization:, role: :owner).account }
  let(:member) { create(:membership, organization:).account }
  let(:project) { create(:project, organization:) }
  let(:path) { "/cli/v1/coworkers/teams" }
  let(:headers) { session_for(owner) }
  let(:team) { Coworkers::Teams::Manage.call(account: owner, organization:, action: :create, name: "LegalBloom").value }
  let(:projects_path) { "#{path}/#{team.id}/projects" }

  around do |example|
    previous = ENV["COWORKERS_ENABLED"]
    ENV["COWORKERS_ENABLED"] = "true"
    host! "127.0.0.1"
    example.run
  ensure
    ENV["COWORKERS_ENABLED"] = previous
  end

  def session_for(person)
    session = Accounts::ApiTokens::Issue.call(account: person, organization:, name: "Team")
    { "Authorization" => "Bearer #{session.value.fetch(:secret)}" }
  end

  def data = response.parsed_body.fetch("data")
  def error = response.parsed_body.fetch("error").fetch("code")

  it "requires a bearer session, an enabled feature and a loopback host and client" do
    get path, as: :json
    expect(response).to have_http_status(:unauthorized)
    host! "www.example.com"
    get path, headers:, as: :json
    expect(response).to have_http_status(:not_found)
    host! "localhost"
    get path, headers: headers.merge("REMOTE_ADDR" => "192.0.2.1"), as: :json
    expect(response).to have_http_status(:not_found)
    ENV["COWORKERS_ENABLED"] = "false"
    get path, headers:, as: :json
    expect(response).to have_http_status(:not_found)
  end

  it "keeps service accounts and external customers out" do
    actors = [ create(:membership, organization:, account: create(:account, :service)), create(:membership, organization:, role: :customer) ]
    actors.each do |actor|
      get path, headers: session_for(actor.account), as: :json
      expect(response).to have_http_status(:forbidden)
    end
  end

  it "lists no teams before the first assignment" do
    get path, headers:, as: :json
    expect(response).to have_http_status(:ok)
    expect(data).to eq([])
    expect(response.headers["Cache-Control"]).to include("no-store")
  end

  it "paginates visible teams in a stable order across the boundary" do
    # Create one page plus one team before measuring the two list requests.
    allow_n_plus_one do
      21.times do |index|
        result = Coworkers::Teams::Manage.call(account: owner, organization:, action: :create, name: format("Project %02d", index))
        expect(result).to be_ok
      end
    end
    get path, headers:, as: :json
    expect(data.size).to eq(20)
    expect(data.first).to include("name" => "Project 00", "projects" => [])
    expect(response.parsed_body.fetch("meta")).to include("page" => 1, "more" => true)
    get path, params: { page: 2 }, headers:, as: :json
    expect(data.sole).to include("name" => "Project 20")
    expect(response.parsed_body.fetch("meta")).to include("page" => 2, "more" => false)
  end

  it "requires management and explicit confirmation before creating a team" do
    post path, params: { name: "Research", confirm: true }, headers: session_for(member), as: :json
    expect(response).to have_http_status(:forbidden)
    post path, params: { name: "Research" }, headers:, as: :json
    expect(error).to eq("R422-CONFIRM-001")
    post path, params: { name: "   ", confirm: true }, headers:, as: :json
    expect(error).to eq("R422-COWORKERS-005")
    expect(Coworkers::Team.count).to eq(0)
  end

  it "uses only the authenticated identity and returns the same team on delivery retries" do
    attrs = { name: "LegalBloom", organization_id: SecureRandom.uuid, created_by_id: member.id, confirm: true }
    post path, params: attrs, headers:, as: :json
    expect(response).to have_http_status(:created)
    record = Coworkers::Team.sole
    expect(data).to eq("id" => record.id)
    expect(record.organization).to eq(organization)
    expect(record.members).to contain_exactly(owner)
    post path, params: attrs.merge(name: " LegalBloom "), headers:, as: :json
    expect(response).to have_http_status(:ok)
    expect(data).to eq("id" => record.id)
    expect(Coworkers::Team.count).to eq(1)
  end

  it "limits team and project visibility in a single list" do
    create(:project_membership, account: member, project:)
    private_project = create(:project, organization:)
    # Build multiple teams outside the list's query budget.
    allow_n_plus_one do
      %w[One Two Private].each do |name|
        squad = Coworkers::Teams::Manage.call(account: owner, organization:, action: :create, name:).value
        squad.memberships.create!(membership: Connections::Membership.find_by!(account: member, organization:)) unless name == "Private"
        squad.links.create!(project:)
        squad.links.create!(project: private_project)
      end
    end
    get path, headers: session_for(member), as: :json
    expect(response).to have_http_status(:ok)
    expect(data.pluck("name")).to contain_exactly("One", "Two")
    expect(data.flat_map { |row| row.fetch("projects") }.pluck("project_id")).to eq([ project.id, project.id ])
    expect(response.body).not_to include(private_project.id)
  end

  it "rejects a foreign project, a foreign team and a member without permission" do
    post projects_path, params: { project_id: create(:project).id, confirm: true }, headers:, as: :json
    expect(error).to eq("R404-COWORKERS-003")
    other = create(:membership, role: :owner)
    foreign = Coworkers::Teams::Manage.call(account: other.account, organization: other.organization, action: :create, name: "Other").value
    post "#{path}/#{foreign.id}/projects", params: { project_id: project.id, confirm: true }, headers:, as: :json
    expect(error).to eq("R404-COWORKERS-003")
    post projects_path, params: { project_id: project.id, confirm: true }, headers: session_for(member), as: :json
    expect(response).to have_http_status(:forbidden)
    expect(team.links).to be_empty
  end

  it "does not let a delayed deletion remove a new link to the same project" do
    post projects_path, params: { project_id: project.id, confirm: true }, headers:, as: :json
    expect(response).to have_http_status(:created)
    previous = data.fetch("id")
    post projects_path, params: { project_id: project.id, confirm: true }, headers:, as: :json
    expect(response).to have_http_status(:ok)
    expect(data.fetch("id")).to eq(previous)
    delete "#{projects_path}/#{previous}", params: { confirm: true }, headers:, as: :json
    expect(response).to have_http_status(:no_content)
    post projects_path, params: { project_id: project.id, confirm: true }, headers:, as: :json
    current = data.fetch("id")
    expect(current).not_to eq(previous)
    delete "#{projects_path}/#{previous}", params: { confirm: true }, headers:, as: :json
    expect(response).to have_http_status(:not_found)
    expect(team.links.reload.sole.id).to eq(current)
  end

  it "refuses a withdrawal without confirmation, by a different team or after visibility was lost" do
    current = team.links.create!(project:)
    second = Coworkers::Teams::Manage.call(account: owner, organization:, action: :create, name: "Other").value
    delete "#{projects_path}/#{current.id}", headers:, as: :json
    expect(error).to eq("R422-CONFIRM-001")
    delete "#{path}/#{second.id}/projects/#{current.id}", params: { confirm: true }, headers:, as: :json
    expect(error).to eq("R404-COWORKERS-003")
    team.memberships.create!(membership: Connections::Membership.find_by!(organization:, account: member))
    Authorization::AccountPermission.create!(account: member, organization:, permission_key: "organization.manage", effect: :allow)
    delete "#{projects_path}/#{current.id}", params: { confirm: true }, headers: session_for(member), as: :json
    expect(error).to eq("R404-COWORKERS-003")
    expect(team.links.reload.sole).to eq(current)
  end
end
