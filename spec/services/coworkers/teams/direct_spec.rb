# frozen_string_literal: true

require "rails_helper"

RSpec.describe Coworkers::Teams::Direct do
  let(:organization) { create(:organization) }
  let(:membership) { create(:membership, organization:, role: :owner) }
  let(:owner) { membership.account }
  let(:project) { create(:project, organization:) }
  let(:message) { say("Organize the LegalBloom website") }

  def say(body, channel: "director")
    entry = Coworkers::Rooms::Directory.new(account: owner, organization:).find(channel)
    room = Coworkers::Room.find_or_create_by!(organization:, identity: entry.identity) { |row| row.assign_attributes(entry.room_attributes) }
    conversation = room.conversation || room.create_conversation!(kind: :coworker, organization:, created_by: owner)
    conversation.messages.create!(organization:, author: owner, body:)
  end

  def open_team(name = "LegalBloom", **changes)
    { "action" => "open_team", "name" => name, "reason" => "The website needs its own squad",
      "lead" => { "name" => "Ada", "instructions" => "Lead the website work" } }.merge(changes.stringify_keys)
  end

  def direct(*commands, source: message) = described_class.call(message: source, commands:)

  before { allow(Coworkers).to receive(:available_to?).and_return(true) }

  it "opens a team with its lead and records who asked and why" do
    change = direct(open_team).value.sole
    team = Coworkers::Team.find_by!(organization:, name: "LegalBloom")
    expect(team.members).to contain_exactly(owner)
    expect(team.roles.sole).to have_attributes(name: "Ada", instructions: "Lead the website work", role_enabled: true)
    expect(change).to have_attributes(status: "applied", action: "open_team", reason: "The website needs its own squad",
                                      message_id: message.id, account_id: owner.id, team_id: team.id, puck_id: team.roles.sole.id)
  end

  it "never gives a project to a team and continues with the remaining commands" do
    changes = direct({ "action" => "link", "project_id" => project.id }, open_team(project_ids: [ project.id ]), open_team("Clubbel")).value
    expect(changes.map(&:status)).to eq(%w[refused refused applied])
    expect(changes.map(&:refusal)).to eq([ "not_allowed", "invalid", nil ])
    expect(Coworkers::Team.where(organization:).pluck(:name)).to eq([ "Clubbel" ])
    expect(Connections::CoworkerProject.where(project:)).to be_empty
  end

  it "applies the same answer only once" do
    first = direct(open_team).value
    expect(direct(open_team, open_team("Second")).value).to eq(first)
    expect(Coworkers::Team.where(organization:).count).to eq(1)
  end

  it "does not adopt an existing team and refuses incomplete requests" do
    existing = Coworkers::Teams::Manage.call(account: owner, organization:, action: :create, name: "LegalBloom").value
    changes = direct(open_team, open_team("A", lead: nil), open_team("B", reason: " "), "open_team").value
    expect(changes.map(&:refusal)).to eq(%w[name_taken invalid invalid invalid])
    expect(existing.reload.roles).to be_empty
    expect(Coworkers::Team.where(organization:)).to contain_exactly(existing)
  end

  it "leaves no team behind when its lead cannot be created" do
    changes = direct(open_team("LegalBloom", lead: { "name" => "Ada", "instructions" => " " })).value
    expect(changes.sole).to have_attributes(status: "refused", refusal: "invalid", team_id: nil)
    expect(Coworkers::Team.where(organization:)).to be_empty
  end

  it "limits how many commands one message can carry" do
    commands = Array.new(described_class::LIMIT + 1) { |index| open_team("Team #{index}") }
    expect(direct(*commands).error.code).to eq("R422-COWORKERS-041")
    expect(Coworkers::Team.where(organization:)).to be_empty
  end

  it "acts only on a live message to the director from a current manager" do
    message.update!(deleted_at: Time.current)
    expect(direct(open_team).error.code).to eq("R404-COWORKERS-041")
    other = say("Organize it")
    membership.update!(role: :member)
    expect(direct(open_team, source: other).error.code).to eq("R404-COWORKERS-041")
    expect(Coworkers::Team.where(organization:)).to be_empty
  end

  it "ignores a message written in a team channel" do
    team = Coworkers::Teams::Manage.call(account: owner, organization:, action: :create, name: "Existing").value
    expect(direct(open_team, source: say("Organize it", channel: "team-#{team.id}")).error.code).to eq("R404-COWORKERS-041")
  end

  describe "undo" do
    let(:change) { direct(open_team).value.sole }

    def undo(actor: owner) = Coworkers::Teams::Undo.call(account: actor, organization:, change_id: change.id)

    it "removes an untouched team and keeps the record of the decision" do
      expect(undo.value).to have_attributes(status: "undone", undone_by_id: owner.id, reason: "The website needs its own squad")
      expect(Coworkers::Team.where(organization:)).to be_empty
      expect(Coworkers::Puck.where(organization:)).to be_empty
      expect(undo.value.status).to eq("undone")
    end

    it "does not discard a team a person has already changed" do
      Coworkers::Teams::Manage.call(account: owner, organization:, action: :link, team_id: change.team_id, project_id: project.id)
      expect(undo.error).to have_attributes(code: "R409-COWORKERS-042", status: :conflict)
      expect(Coworkers::Team.find(change.team_id).projects).to contain_exactly(project)
    end

    it "is reserved to the person who asked, while they manage the organization" do
      other = create(:membership, organization:).account
      Authorization::AccountPermission.create!(account: other, organization:, permission_key: "organization.manage", effect: :allow)
      expect(undo(actor: other).error.code).to eq("R404-COWORKERS-042")
      change
      membership.update!(role: :member)
      expect(undo.error.code).to eq("R404-COWORKERS-042")
      expect(change.reload.status).to eq("applied")
    end
  end
end
