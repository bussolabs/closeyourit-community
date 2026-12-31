# frozen_string_literal: true

require "rails_helper"

RSpec.describe "Coworker team administration" do
  let(:organization) { create(:organization) }
  let(:owner) { create(:membership, organization:, role: :owner).account }
  let(:person) { create(:membership, organization:).account }
  let(:project) { create(:project, organization:) }

  def manage(action, actor: owner, **attributes)
    Coworkers::Teams::Manage.call(account: actor, organization:, action:, **attributes)
  end

  let(:team) { manage(:create, name: " LegalBloom ").value }
  let(:role) { manage(:add_role, team_id: team.id, name: "Reviewer", instructions: "Review changes").value }

  it "creates an empty team, then adds a person and assigns a role to one project" do
    expect(team.name).to eq("LegalBloom")
    expect(team.members).to contain_exactly(owner)
    expect(team.projects).to be_empty
    expect(manage(:add_member, team_id: team.id, account_id: person.id)).to be_ok
    expect(manage(:link, team_id: team.id, project_id: project.id)).to be_ok
    expect(manage(:grant, team_id: team.id, puck_id: role.id, project_id: project.id)).to be_ok
    expect(team.reload.members).to contain_exactly(owner, person)
    expect(role.reload.projects).to contain_exactly(project)
    expect(person.directly_accessible_projects).to be_empty
    expect(Authorization::VisibleScope.new(account: person, organization:).projects).to be_empty
  end

  it "checks management permission even with valid identifiers" do
    expect(manage(:create, actor: person, name: "Other").error.code).to eq("R403-COWORKERS-003")
    expect(manage(:link, actor: person, team_id: team.id, project_id: project.id).error.code).to eq("R403-COWORKERS-003")
    expect(team.projects).to be_empty
  end

  it "does not accept a personal Puck as a role or a project from another tenant" do
    private_puck = Coworkers::Puck.create!(organization:, account: owner, name: "Private", instructions: "Review")
    expect(manage(:link, team_id: team.id, project_id: create(:project).id).error.code).to eq("R404-COWORKERS-003")
    expect(manage(:link, team_id: team.id, project_id: project.id)).to be_ok
    expect(manage(:grant, team_id: team.id, project_id: project.id, puck_id: private_puck.id).error.code).to eq("R404-COWORKERS-003")
    expect(manage(:disable, team_id: team.id, puck_id: private_puck.id).error.code).to eq("R404-COWORKERS-003")
    expect(private_puck.reload.visibility).to eq("personal")
  end

  it "prevents the last manager from leaving and permits explicit owner recovery after an organization departure" do
    expect(manage(:remove_member, team_id: team.id, account_id: owner.id).error.code).to eq("R403-COWORKERS-003")
    expect(team.members).to contain_exactly(owner)
    Connections::Membership.find_by!(account: owner, organization:).destroy!
    successor = create(:membership, organization:, role: :owner).account
    expect(manage(:link, actor: successor, team_id: team.id, project_id: project.id).error.code).to eq("R404-COWORKERS-003")
    expect(manage(:recover, actor: successor, team_id: team.id, account_id: person.id).error.code).to eq("R403-COWORKERS-003")
    Authorization::AccountPermission.create!(account: person, organization:, permission_key: "organization.manage", effect: :allow)
    expect(manage(:recover, actor: person, team_id: team.id, account_id: person.id).error.code).to eq("R403-COWORKERS-003")
    expect(manage(:recover, actor: successor, team_id: team.id, account_id: person.id)).to be_ok
    expect(team.reload.members).to contain_exactly(person)
    expect(manage(:link, actor: person, team_id: team.id, project_id: project.id).error.code).to eq("R404-COWORKERS-003")
    expect(manage(:add_role, actor: person, team_id: team.id, name: "Review", instructions: "Review")).to be_ok
  end

  it "denies a former manager, a customer, a service account and a foreign organization" do
    permission = Authorization::AccountPermission.create!(account: person, organization:, permission_key: "organization.manage", effect: :allow)
    expect(manage(:add_member, team_id: team.id, account_id: person.id)).to be_ok
    permission.destroy!
    expect(manage(:disable, actor: person, team_id: team.id, puck_id: role.id).error.code).to eq("R403-COWORKERS-003")
    customer = create(:membership, organization:, role: :customer)
    service = create(:membership, organization:, account: create(:account, :service))
    [ customer.account, service.account, create(:account, god: true) ].each do |actor|
      expect(manage(:create, actor:, name: "Other").error.code).to eq("R403-COWORKERS-003")
      expect(manage(:add_member, team_id: team.id, account_id: actor.id).error.code).to eq("R404-COWORKERS-003")
    end
    foreign = create(:membership, role: :owner)
    result = Coworkers::Teams::Manage.call(account: foreign.account, organization: foreign.organization, action: :link,
                                            team_id: team.id, project_id: project.id)
    expect(result.error.code).to eq("R404-COWORKERS-003")
  end

  it "returns the original team on retry and rejects invalid names, unknown commands and ambiguous identifiers" do
    [ nil, "", "   ", "a" * 81 ].each do |name|
      expect(manage(:create, name:).error.code).to eq("R422-COWORKERS-005")
    end
    expect(manage(:create, name: "a" * 80)).to be_ok
    expect(manage(:create, name: team.name).value).to eq(team)
    expect(manage(:unknown, team_id: team.id).error.code).to eq("R422-COWORKERS-005")
    expect(manage(:link, team_id: team.id, project_id: [ project.id ]).error.code).to eq("R404-COWORKERS-003")
    expect(manage(:link, team_id: [ team.id ], project_id: project.id).error.code).to eq("R404-COWORKERS-003")
  end
end
