# frozen_string_literal: true

require "rails_helper"

RSpec.describe Coworkers::Rooms::Directory do
  let(:organization) { create(:organization) }
  let(:account) { create(:membership, organization:, role: :owner).account }
  let(:project) { create(:project, organization:) }
  let(:team) { manage(:create, name: "LegalBloom") }

  around do |example|
    previous = ENV["COWORKERS_ENABLED"]
    ENV["COWORKERS_ENABLED"] = "true"
    example.run
  ensure
    ENV["COWORKERS_ENABLED"] = previous
  end

  def manage(action, **options)
    result = Coworkers::Teams::Manage.call(account:, organization:, action:, **options)
    raise result.error if result.err?

    result.value
  end

  def titles(person = account) = described_class.new(account: person, organization:).entries.map(&:title)

  def role(name)
    manage(:add_role, team_id: team.id, name:, instructions: "Review", project_ids: [ project.id ])
  end

  it "is empty without a person, for outsiders and for an unknown storage permission" do
    expect(titles(nil)).to be_empty
    expect(titles(create(:account))).to be_empty
    expect(described_class.new(account:, organization:, storage: Object.new).entries).to be_empty
  end

  it "shows a project puck only to people who can see the project" do
    Coworkers::Puck.create!(organization:, account:, visibility: "team", project:, name: "Shared", instructions: "Review")
    peer = create(:membership, organization:, role: :member).account
    expect(titles).to include("Shared")
    expect(titles(peer)).not_to include("Shared")
  end

  it "tells apart roles with the same name and hides suspended ones" do
    manage(:link, team_id: team.id, project_id: project.id)
    roles = [ role("Editor"), role("Editor") ]
    expect(titles).to include(*roles.map { |item| "Editor · #{item.id.first(8)}" })
    manage(:disable, team_id: team.id, puck_id: roles.last.id)
    expect(titles).to include("Editor")
    expect(titles.grep(/Editor/).size).to eq(1)
  end
end
