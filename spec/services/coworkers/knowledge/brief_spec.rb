# frozen_string_literal: true

require "rails_helper"

RSpec.describe "Authorized Puck knowledge" do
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
    manage(:link, team_id: team.id, project_id: project.id)
    @role = manage(:add_role, team_id: team.id, name: "Reader", instructions: "Review", project_ids: [ project.id ])
  end

  def task(parent: nil, kind: "task")
    scope = Coworkers::Scope.capture(account: owner, organization:, puck: @role, project_id: project.id,
                                    mandate: { "listed" => true, "project_ids" => [ project.id ] }, parent:)
    @role.runs.create!(kind:, status: "completed", input: "Private chat", account: owner, scope:, parent_run: parent,
                       context: { "approvedMemory" => "Private preferences" })
  end

  def prepare(run)
    Coworkers::Scope.prepare_knowledge(account: owner, organization:, run_id: run.id)
  end

  it "rechecks the entire role chain and retrieves only the latest approved text after preparation" do
    top = task
    mid = task(parent: top)
    leaf = task(parent: mid)
    first = propose.value
    expect(decide(first)).to be_ok
    handle = prepare(leaf).value
    expect(handle.inspect).not_to include(first.body, "Private preferences", "Private chat")
    before = handle.read(account: owner, organization:).value
    expect(before.entries.map(&:body)).to eq([ first.body ])
    second = propose(previous_id: first.id, expected_version: first.version, body: "Updated").value
    expect(decide(second)).to be_ok
    memo = handle.read(account: owner, organization:).value
    expect(memo.entries.map(&:body)).to eq([ "Updated" ])
    expect(memo.revision).not_to eq(before.revision)
    expect(handle.read(account: peer, organization:)).to be_err
    expect(handle.read(account: owner, organization:, query: "identifiers").value.entries).to be_empty
    top.update!(stop_requested: true)
    expect(handle.read(account: owner, organization:)).to be_err
    expect(prepare(leaf)).to be_err
  end

  it "refuses a child from another team even when both teams share a project and owner" do
    first = task
    other = manage(:create, name: "CloseYourIt")
    manage(:link, team_id: other.id, project_id: project.id)
    @role = manage(:add_role, team_id: other.id, name: "Reviewer", instructions: "Review", project_ids: [ project.id ])
    child = task(parent: first)
    expect(prepare(child)).to be_err
  end

  it "rejects a suggestion and its prepared brief once the source has been superseded" do
    run = task(kind: "chat")
    row = propose(project_id: project.id, run_id: run.id).value
    handle = prepare(run).value
    run.update!(proposal_superseded: true)
    expect(prepare(run)).to be_err
    expect(handle.read(account: owner, organization:)).to be_err
    expect(decide(row, project_id: project.id)).to be_err
  end

  it "does not promote a private chat or an unapproved suggestion and never reuses a replaced grant" do
    run = task(kind: "chat")
    private_puck = Coworkers::Puck.create!(organization:, account: owner, name: "Private", instructions: "Review")
    personal = private_puck.runs.create!(kind: "chat", status: "completed", input: "Private", account: owner, scope: run.scope)
    expect(propose(project_id: project.id, run_id: personal.id)).to be_err
    expect(prepare(personal)).to be_err
    draft = propose(project_id: project.id, run_id: run.id).value
    expect(draft.author_name).to eq(@role.name)
    handle = prepare(run).value
    expect(handle.read(account: owner, organization:).value.entries).to be_empty
    expect(decide(draft, project_id: project.id)).to be_ok
    expect(handle.read(account: owner, organization:).value.entries.sole.id).to eq(draft.id)
    manage(:revoke, team_id: team.id, puck_id: @role.id, project_id: project.id)
    manage(:grant, team_id: team.id, puck_id: @role.id, project_id: project.id)
    expect(handle.read(account: owner, organization:)).to be_err
    expect(prepare(run)).to be_err
  end
end
