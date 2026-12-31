# frozen_string_literal: true

require "rails_helper"

RSpec.describe "Project access of a Puck role" do
  let(:organization) { create(:organization) }
  let(:owner) { create(:membership, organization:, role: :owner).account }
  let(:person) { create(:membership, organization:).account }
  let(:rails) { create(:project, organization:, key: "LBRA") }
  let(:web) { create(:project, organization:, key: "LBWB") }
  let(:team) { manage(:create, name: "LegalBloom") }
  let(:role) { manage(:add_role, team_id: team.id, name: "Reviewer", instructions: "Review") }

  def manage(action, **options)
    result = Coworkers::Teams::Manage.call(organization:, account: owner, action:, **options)
    raise result.error if result.err?

    result.value
  end

  def link(project, squad: team, puck: role)
    manage(:link, team_id: squad.id, project_id: project.id)
    manage(:grant, team_id: squad.id, puck_id: puck.id, project_id: project.id)
  end

  def access(account = owner)
    Coworkers::Teams::Access.call(organization:, account:, team_id: team.id)
  end

  def capture(project: rails, account: owner, ids: [ rails.id ], parent: nil)
    Coworkers::Scope.capture(account:, organization:, puck: role, project_id: project.id,
                             mandate: { "listed" => true, "project_ids" => ids }, parent:)
  end

  def run_for(account = owner)
    role.runs.create!(kind: "task", status: "completed", input: "Review", account:, scope: capture(account:))
  end

  it "keeps two and three projects distinct even for the owner, allowing explicit sharing" do
    link(rails)
    link(web)
    second = manage(:create, name: "CloseYourIt")
    specialist = manage(:add_role, team_id: second.id, name: "Developer", instructions: "Implement")
    %w[CYRA CYFL CYWB].each { |key| link(create(:project, organization:, key:), squad: second, puck: specialist) }
    expect(access.value.project_ids).to match_array([ rails.id, web.id ])
    expect(access.value.roles.keys).to eq([ role.id ])
    expect(access.value.roles.fetch(role.id).grants.keys).to match_array([ rails.id, web.id ])
    expect(Coworkers::Scope.capture(account: owner, organization:, puck: role)["project_ids"]).to be_empty
    expect(capture(ids: [ rails.id, web.id ])).to include("project_ids" => [ rails.id ], "group_ids" => [], "full_access" => false)
    expect(capture(ids: [ web.id ])["project_ids"]).to be_empty
    link(rails, squad: second, puck: specialist)
    expect(specialist.projects.count).to eq(4)
    expect(access.value.roles.keys).to eq([ role.id ])
  end

  it "intersects the person's existing access with team and role grants and live membership" do
    link(rails)
    manage(:link, team_id: team.id, project_id: web.id)
    membership = create(:project_membership, account: person, project: rails)
    expect(access(person).error.code).to eq("R404-COWORKERS-003")
    manage(:add_member, team_id: team.id, account_id: person.id)
    expect(access(person).value.project_ids).to eq([ rails.id ])
    expect(capture(project: web, ids: [ web.id ])["project_ids"]).to be_empty
    run = run_for(person)
    expect(Coworkers::Scope.context_for(run).projects).to contain_exactly(rails)
    membership.destroy!
    expect(Coworkers::Scope.snapshot(run).project_ids).to be_empty
    expect(access(person).value.roles).to be_empty
  end

  it "keeps an old run revoked after unlinking and granting the same project again" do
    link(rails)
    run = run_for
    manage(:unlink, team_id: team.id, project_id: rails.id)
    expect(Coworkers::Scope.snapshot(run).project_ids).to be_empty
    link(rails)
    expect(Coworkers::Scope.snapshot(run).project_ids).to be_empty
    expect(Coworkers::Scope.snapshot(run_for).project_ids).to eq([ rails.id ])
  end

  it "rejects a stale role and an earlier grant after reactivation" do
    link(rails)
    run = run_for
    manage(:disable, team_id: team.id, puck_id: role.id)
    expect(access.value.roles).to be_empty
    expect(capture["project_ids"]).to be_empty
    expect(Coworkers::Scope.snapshot(run).project_ids).to be_empty
    manage(:enable, team_id: team.id, puck_id: role.id)
    expect(Coworkers::Scope.snapshot(run).project_ids).to be_empty
    expect(capture["project_ids"]).to eq([ rails.id ])
  end

  it "rechecks the stored mandate when a caller retained an old run" do
    link(rails)
    run = run_for
    expect(Coworkers::Scope.snapshot(run).project_ids).to eq([ rails.id ])
    Coworkers::Run.find(run.id).update!(scope: run.scope.merge("project_ids" => []))
    expect(Coworkers::Scope.snapshot(run).project_ids).to be_empty
  end

  it "rejects a corrupt second entry even when only one project ID is truthy" do
    link(rails)
    run = run_for
    run.update!(scope: run.scope.merge("project_ids" => [ rails.id, nil ]))
    expect(Coworkers::Scope.snapshot(run).project_ids).to be_empty
  end

  it "does not transfer a private history or queue a new role through the unscoped legacy runtime" do
    private_puck = Coworkers::Puck.create!(organization:, account: owner, name: "Private", instructions: "Personal", memory: "Personal")
    old = Coworkers::Puck.create!(organization:, account: owner, name: "Old", instructions: "Review", visibility: "team", project: rails)
    link(rails)
    link(web)
    expect(Authorization::VisibleScope.new(account: owner, organization:).coworker_puckies).to contain_exactly(private_puck, old)
    expect(Coworkers::Scope.capture(account: owner, organization:, puck: old)["project_ids"]).to eq([ rails.id ])
    expect(Coworkers::Scope.capture(account: owner, organization:, puck: private_puck)["project_ids"]).to contain_exactly(rails.id, web.id)
    expect(role.memory).to be_empty
    expect { private_puck.update!(visibility: "team", team:, role_enabled: true) }.to raise_error(ActiveRecord::RecordInvalid)
    expect { role.context_for("chat", "Review", scope: capture) }.to raise_error(ActiveRecord::RecordNotFound)
    expect { Coworkers::Start.call(puck: role, account: owner, input: "Review", kind: "chat") }.to raise_error(ActiveRecord::RecordNotFound)
    expect(role.runs).to be_empty
  end

  it "invalidates the original assignment when someone rejoins the team or organization" do
    link(rails)
    create(:project_membership, account: person, project: rails)
    manage(:add_member, team_id: team.id, account_id: person.id)
    run = run_for(person)
    manage(:remove_member, team_id: team.id, account_id: person.id)
    expect(access(person)).to be_err
    manage(:add_member, team_id: team.id, account_id: person.id)
    expect(Coworkers::Scope.snapshot(run).project_ids).to be_empty
    expect(Coworkers::Scope.snapshot(run_for(person)).project_ids).to eq([ rails.id ])
    Connections::Membership.find_by!(organization:, account: person).destroy!
    create(:membership, organization:, account: person)
    expect(access(person)).to be_err
  end

  it "checks a live parent and never lets a role delegate to the legacy runtime" do
    link(rails)
    link(web)
    parent = run_for
    expect(capture(parent:, project: web, ids: [ web.id ])["project_ids"]).to be_empty
    expect(capture(parent:)["project_ids"]).to eq([ rails.id ])
    private_puck = Coworkers::Puck.create!(organization:, account: owner, name: "Private", instructions: "Personal")
    expect(Coworkers::Scope.capture(account: owner, organization:, puck: private_puck, parent:)["project_ids"]).to be_empty
    expect do
      Coworkers::Start.call(puck: private_puck, account: owner, input: "Review", kind: "task", parent_run: parent)
    end.to raise_error(ActiveRecord::RecordNotFound)
    expect(private_puck.runs).to be_empty
    child = role.runs.create!(kind: "task", status: "completed", input: "Check", account: owner, parent_run: parent,
                              scope: capture(parent:))
    expect(Coworkers::Scope.snapshot(child).project_ids).to eq([ rails.id ])
    Coworkers::Run.find(parent.id).update!(stop_requested: true)
    expect(Coworkers::Scope.snapshot(child).project_ids).to be_empty
    expect(capture(parent:)["project_ids"]).to be_empty
  end

  it "requires an explicit listed mandate and cannot revive an earlier role grant" do
    link(rails)
    [ nil, {}, { "project_ids" => [ rails.id ] }, { "listed" => true, "project_ids" => rails.id } ].each do |mandate|
      stored = Coworkers::Scope.capture(account: owner, organization:, puck: role, project_id: rails.id, mandate:)
      expect(stored).to eq("listed" => true, "project_ids" => [], "group_ids" => [], "full_access" => false)
    end
    old = run_for
    manage(:revoke, team_id: team.id, puck_id: role.id, project_id: rails.id)
    manage(:grant, team_id: team.id, puck_id: role.id, project_id: rails.id)
    expect(Coworkers::Scope.snapshot(old).project_ids).to be_empty
    old.update!(scope: { "full_access" => true })
    expect(Coworkers::Scope.snapshot(old).project_ids).to be_empty
  end

  it "keeps deferred work out of the legacy local and remote executors" do
    keys = %w[COWORKERS_ENABLED COWORKERS_RUNTIME COWORKERS_ACCOUNT_IDS COWORKERS_ORGANIZATION_ID]
    original = keys.to_h { |key| [ key, ENV[key] ] }
    ENV.update(keys.zip([ "true", "local", owner.id, organization.id ]).to_h)
    link(rails)
    queued = role.runs.create!(account: owner, kind: "chat", status: "queued", input: "Review", scope: capture, stop_requested: true)
    expect(Coworkers::Worker.scope).not_to include(queued)
    Coworkers::ExecuteJob.perform_now(queued.id)
    expect(queued.reload.status).to eq("queued")
    schedule = role.schedules.create!(created_by: owner, frequency: "hourly", hour: 10, minute: 5, input: "Review", time_zone: "UTC")
    expect { Coworkers::TickJob.perform_now(schedule.next_run_at + 1.minute) }.not_to change(role.runs, :count)
    expect(schedule.reload).to be_paused
  ensure
    ENV.update(original)
  end
end
