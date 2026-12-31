# frozen_string_literal: true

require "rails_helper"

RSpec.describe "Authorized shared knowledge" do
  let(:organization) { create(:organization) }
  let(:owner) { create(:membership, organization:, role: :owner).account }
  let(:peer) { create(:membership, organization:, role: :member).account }
  let(:project) { create(:project, organization:) }
  let(:team) { manage(:create, name: "LegalBloom") }
  let(:room) { { account: owner, organization:, team_id: team.id } }

  around do |example|
    previous = ENV["COWORKERS_ENABLED"]
    ENV["COWORKERS_ENABLED"] = "true"
    example.run
  ensure
    ENV["COWORKERS_ENABLED"] = previous
  end

  def manage(action, **options)
    result = Coworkers::Teams::Manage.call(account: owner, organization:, action:, **options)
    raise result.error if result.err?

    result.value
  end

  def list(**options)
    Coworkers::Knowledge::Browse.call(**room, **options)
  end

  def propose(**options)
    attrs = room.merge(title: "Privacy", body: "Remove identifiers", source: "Team review", **options)
    Coworkers::Knowledge::Suggest.call(**attrs)
  end

  def decide(item, command = "approve", **options)
    Coworkers::Knowledge::Decide.call(**room, id: item.id, version: item.version, command:, confirmed: true, **options)
  end

  before do
    manage(:add_member, team_id: team.id, account_id: peer.id)
    manage(:link, team_id: team.id, project_id: project.id)
  end

  it "requires confirmation, keeps revisions and only returns current approved texts to a peer" do
    draft = propose(account: peer).value
    expect(list(account: peer).value.entries).to be_empty
    expect(decide(draft, account: peer)).to be_err
    expect(decide(draft, confirmed: false)).to be_err
    expect(decide(draft)).to be_ok
    expect(list(account: peer).value.entries.sole).to have_attributes(title: "Privacy", version: 1, body: "Remove identifiers",
      author_name: peer.name, reviewer_name: owner.name, source: "Team review", kind: "team")
    next_item = propose(previous_id: draft.id, expected_version: 1, body: "Use aliases").value
    expect(list.value.entries.sole.version).to eq(1)
    expect(decide(next_item, version: 1)).to be_err
    expect(decide(next_item)).to be_ok
    expect(list(account: peer, query: "identifiers").value.entries).to be_empty
    expect(list(account: peer, query: "ALIASES").value.entries.sole.version).to eq(2)
    expect(list(view: "history").value.entries.map(&:version)).to include(1)
    expect(propose(previous_id: draft.id, expected_version: 1)).to be_err
    manage(:remove_member, team_id: team.id, account_id: peer.id)
    expect(list(account: peer, query: "aliases")).to be_err
    expect(list(account: peer, view: "history")).to be_err
  end

  it "paginates within the current scope and treats SQL wildcard characters literally" do
    21.times do |index|
      row = propose(title: "Rule #{index}", body: index.zero? ? "Review 75%" : "Review").value
      expect(decide(row)).to be_ok
    end
    expect(list(account: peer, query: "%").value.entries.sole.title).to eq("Rule 0")
    expect(list(account: peer, query: "_").value.entries).to be_empty
    page = list(account: peer).value
    expect(page.entries.length).to eq(20)
    expect(page.more).to be(true)
    last = list(account: peer, page: 2).value
    expect(last.more).to be(false)
    expect(page.entries.map(&:id)).not_to include(last.entries.sole.id)
    expect(list(account: peer, page: 3).value.entries).to be_empty
    expect(list(account: peer, page: 0)).to be_err
    manage(:remove_member, team_id: team.id, account_id: peer.id)
    expect(list(account: peer, page: 2)).to be_err
  end

  it "drops a read if the team seat disappears while reading the collection" do
    expect(decide(propose.value)).to be_ok
    seat = team.memberships.joins(:membership).find_by!(connections_memberships: { account_id: peer.id })
    callback = lambda do |_event, _start, _finish, _id, payload|
      next unless payload[:name] == "Coworkers::KnowledgeEntry Load" && !seat.destroyed?

      seat.destroy!
    end
    ActiveSupport::Notifications.subscribed(callback, "sql.active_record") do
      expect(list(account: peer)).to be_err
    end
  end

  it "rejects or retires an entry once and refuses other commands" do
    draft = propose.value
    expect(decide(draft, "publish")).to be_err
    expect(decide(draft, "retire")).to be_err
    expect(decide(draft, "reject").value.status).to eq("rejected")
    expect(decide(draft)).to be_err
    entry = propose(title: "Second").value
    expect(decide(entry, version: 9)).to be_err
    expect(decide(entry)).to be_ok
    expect(decide(entry, "retire").value.status).to eq("retired")
    expect(list.value.entries).to be_empty
  end

  it "refuses missing people, unreadable text and unsigned receipts" do
    expect(list(account: nil)).to be_err
    expect(list(account: create(:membership, organization:).account)).to be_err
    expect(list(project_id: SecureRandom.uuid)).to be_err
    [ nil, "a\0b", "\xFF", "a" * 100_000 ].each { |body| expect(propose(body:)).to be_err }
    [ nil, "forged", 1 ].each { |token| expect(propose(token:)).to be_err }
    expect(propose(token: list.value.token)).to be_ok if list.value.respond_to?(:token)
  end

  it "rejects misleading display controls in a source or title" do
    expect(propose(title: "Do\u202Enot")).to be_err
    expect(propose(source: "Minutes\u0001")).to be_err
  end

  it "binds decisions to the original team and project link and checks access on every history lookup" do
    grant = create(:project_membership, account: peer, project:)
    decision = propose(project_id: project.id).value
    expect(decide(decision, project_id: project.id)).to be_ok
    expect(list(account: peer).value.entries).to be_empty
    expect(list(account: peer, project_id: project.id).value.entries.sole.kind).to eq("project")
    other = manage(:create, name: "Another team")
    manage(:link, team_id: other.id, project_id: project.id)
    expect(list(team_id: other.id, project_id: project.id).value.entries).to be_empty
    grant.destroy!
    expect(list(account: peer, project_id: project.id)).to be_err
    manage(:unlink, team_id: team.id, project_id: project.id)
    manage(:link, team_id: team.id, project_id: project.id)
    expect(list(project_id: project.id).value.entries).to be_empty
    expect(decide(decision, "retire", project_id: project.id)).to be_err
  end
end
