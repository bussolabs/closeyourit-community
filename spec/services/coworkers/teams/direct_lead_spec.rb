# frozen_string_literal: true

require "rails_helper"

RSpec.describe Coworkers::Teams::Direct, "from a team lead" do
  let(:organization) { create(:organization) }
  let(:owner) { create(:membership, organization:, role: :owner).account }
  let(:project) { create(:project, organization:, key: "SITE") }
  let(:hidden) { create(:project, organization:, key: "BANK") }
  let(:team) { manage(:create, name: "LegalBloom") }
  let(:other) { manage(:create, name: "Clubbel") }
  let!(:lead) do
    manage(:link, team_id: team.id, project_id: project.id)
    manage(:add_role, team_id: team.id, name: "Ada", instructions: "Lead", project_ids: [ project.id ])
  end
  let(:message) { say("Someone must test the website") }

  before { allow(Coworkers).to receive(:available_to?).and_return(true) }

  def manage(action, **attributes)
    result = Coworkers::Teams::Manage.call(account: owner, organization:, action:, **attributes)
    raise result.error if result.err?

    result.value
  end

  def say(body, place = team)
    entry = Coworkers::Rooms::Directory.new(account: owner, organization:).find("team-#{place.id}")
    room = Coworkers::Room.find_or_create_by!(organization:, identity: entry.identity) { |row| row.assign_attributes(entry.room_attributes) }
    conversation = room.conversation || room.create_conversation!(kind: :coworker, organization:, created_by: owner)
    conversation.messages.create!(organization:, author: owner, body:)
  end

  def add_role(name = "Teo", **changes)
    { "action" => "add_role", "name" => name, "reason" => "Nobody tests", "instructions" => "Test the website", "projects" => [ "SITE" ] }
      .merge(changes.stringify_keys)
  end

  def suspend(role) = { "action" => "suspend_role", "role" => role, "reason" => "Work is over" }
  def direct(*commands, actor: lead, source: message) = described_class.call(message: source, commands:, actor:)

  it "creates a role that reports to the lead and sees only the team's project" do
    change = direct(add_role).value.sole
    role = team.roles.find_by!(name: "Teo")
    expect(role.projects).to contain_exactly(project)
    expect(Connections::PuckSupervisor.find_by!(puck_id: role.id).supervisor_id).to eq(lead.id)
    expect(change).to have_attributes(status: "applied", action: "add_role", reason: "Nobody tests", actor_puck_id: lead.id,
                                      team_id: team.id, puck_id: role.id)
  end

  it "refuses projects the team does not have and changes nothing" do
    hidden
    manage(:link, team_id: other.id, project_id: hidden.id)
    changes = direct(add_role("A", projects: [ "BANK" ]), add_role("B", projects: "SITE"), add_role("C", instructions: " ")).value
    expect(changes.map(&:refusal)).to eq(%w[project_unavailable invalid invalid])
    expect(team.roles.ids).to eq([ lead.id ])
  end

  it "may not give a role a team project the lead itself cannot see" do
    hidden
    manage(:link, team_id: team.id, project_id: hidden.id)
    expect(direct(add_role(projects: %w[SITE BANK])).value.sole.refusal).to eq("project_unavailable")
    expect(team.roles.ids).to eq([ lead.id ])
  end

  it "cannot open teams, link projects or act in another team" do
    changes = direct({ "action" => "open_team", "name" => "X" }, { "action" => "link", "project_id" => project.id }).value
    expect(changes.map(&:refusal)).to eq(%w[not_allowed not_allowed])
    expect(direct(add_role, source: say("Hire", other)).error.code).to eq("R404-COWORKERS-041")
    expect(other.roles).to be_empty
  end

  it "suspends a role of its squad and receives its open work, but never itself" do
    direct(add_role)
    role = team.roles.find_by!(name: "Teo")
    changes = direct(suspend("Teo"), suspend("Ada"), suspend("Nobody"), source: say("The tests are over")).value
    expect(changes.map(&:refusal)).to eq([ nil, "role_unavailable", "role_unavailable" ])
    expect(role.reload.role_enabled).to be(false)
    expect(lead.reload.role_enabled).to be(true)
  end

  it "does not accept a duplicate role name" do
    expect(direct(add_role("ada")).value.sole.refusal).to eq("name_taken")
  end

  it "loses the power as soon as it stops leading the team" do
    direct(add_role)
    role = team.roles.find_by!(name: "Teo")
    expect(direct(add_role("Mia"), actor: role, source: say("Hire Mia")).value.sole.refusal).to eq("not_allowed")
    source = say("Hire Mia")
    manage(:add_role, team_id: team.id, name: "Second lead", instructions: "Lead", project_ids: [ project.id ])
    expect(direct(add_role("Mia"), source:).value.sole.refusal).to eq("not_allowed")
    expect(team.roles.pluck(:name)).not_to include("Mia")
  end
end
