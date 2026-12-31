# frozen_string_literal: true

require "rails_helper"

RSpec.describe "Coworker reporting lines" do
  let(:organization) { create(:organization) }
  let(:account) { create(:membership, organization:, role: :owner).account }
  let(:project) { create(:project, organization:) }
  let(:team) { Coworkers::Teams::Manage.call(account:, organization:, action: :create, name: "LegalBloom").value }
  let(:lead) { add("Lead") }
  let(:reviewer) { add("Reviewer") }
  let(:specialist) { add("Specialist") }

  before { manage(:link, project_id: project.id) }

  def manage(action, actor: account, **args)
    Coworkers::Teams::Manage.call(organization:, account: actor, team_id: team.id, action:, **args)
  end

  def add(name)
    manage(:add_role, name:, instructions: "Review", project_ids: [ project.id ]).value
  end

  def assign(role, supervisor, **options)
    manage(:report_to, puck_id: role.id, supervisor_id: supervisor&.id, expected_version: team.reload.hierarchy_version, **options)
  end

  def chart(actor = account)
    Coworkers::Teams::Chart.call(organization:, account: actor, team_id: team.id).value
  end

  def proposal_for(puck)
    ticket = create(:ticket, :agent_workable, organization:, project:, with_agent_workflow: true)
    mandate = { "listed" => true, "project_ids" => [ project.id ] }
    scope = Coworkers::Scope.capture(account:, organization:, puck:, project_id: project.id, mandate:)
    run = puck.runs.create!(kind: "chat", status: "completed", input: "Review", account:, scope:)
    payload = { ticket_id: ticket.id, project_id: project.id, destination: "puckies", execution_version: 0,
                expires_at: 1.day.from_now.iso8601 }
    run.action_proposals.create!(organization:, account:, kind: :start_agent_work, payload:)
  end

  def approve(puck)
    proposal = proposal_for(puck)
    expect(Assistant::Proposals::Confirm.call(proposal:, account:, organization:)).to be_ok
    Coworkers::Assignment.find_by!(proposal_id: proposal.id)
  end

  def claim(assignment)
    Coworkers::Assignments::Claim.call(account:, organization:, ticket_id: assignment.ticket_id, proposal_id: assignment.proposal_id,
                                       version: assignment.version, attempt_id: SecureRandom.uuid)
  end

  it "allows several levels and rejects self, indirect cycles and stale writes" do
    original = team.reload.hierarchy_version
    expect(assign(reviewer, lead)).to be_ok
    expect(assign(specialist, reviewer)).to be_ok
    expect(chart.roles.map(&:depth)).to eq([ 0, 1, 2 ])
    expect(assign(lead, specialist)).to be_err
    expect(assign(lead, lead)).to be_err
    expect(assign(specialist, lead, expected_version: original)).to be_err
    expect(chart.roles.map(&:supervisor_id)).to eq([ nil, lead.id, reviewer.id ])
    expect(assign(specialist, lead)).to be_ok
    expect(chart.roles.map(&:depth)).to eq([ 0, 1, 1 ])
    expect(assign(specialist, nil)).to be_ok
    expect(chart.roles.find { |item| item.id == specialist.id }.supervisor_id).to be_nil
  end

  it "transfers accountability without changing or reauthorizing the approved execution" do
    assignment = approve(specialist)
    original = assignment.attributes.except("responsible_puck_id", "reassigned_by_id", "reassigned_at", "handoff_reason", "updated_at")
    expect(assign(specialist, lead)).to be_ok
    expect(Coworkers::Scope.snapshot(assignment.run).project_ids).to eq([ project.id ])
    expect(manage(:disable, puck_id: specialist.id, supervisor_id: reviewer.id)).to be_ok
    expect(assignment.reload).to have_attributes(responsible_puck_id: reviewer.id, reassigned_by_id: account.id, handoff_reason: "supervisor")
    expect(assignment.attributes.slice(*original.keys)).to eq(original)
    expect(chart.work.sole.responsible_name).to eq("Reviewer")
    expect(claim(assignment)).to be_err
    expect(manage(:enable, puck_id: specialist.id)).to be_ok
    expect(chart.work.sole.responsible_name).to eq("Reviewer")
    expect(claim(assignment)).to be_err
    expect(manage(:disable, puck_id: reviewer.id)).to be_ok
    expect(assignment.reload).to have_attributes(responsible_puck_id: nil, handoff_reason: "requester")
    expect(chart.work.sole.responsible_name).to eq(account.name)
  end

  it "moves pending responsibilities and direct reports together and refuses a reserved role" do
    expect(assign(reviewer, lead)).to be_ok
    expect(assign(specialist, reviewer)).to be_ok
    work = [ approve(reviewer), approve(reviewer) ]
    expect(manage(:disable, puck_id: reviewer.id)).to be_ok
    expect(work.map { |item| item.reload.responsible_puck_id }).to eq([ lead.id, lead.id ])
    expect(chart.roles.find { |item| item.id == specialist.id }.supervisor_id).to eq(lead.id)
    assignment = approve(specialist)
    expect(claim(assignment)).to be_ok
    expect(manage(:disable, puck_id: specialist.id)).to be_err
    expect(specialist.reload.role_enabled).to be(true)
    expect(assignment.reload.responsible_puck_id).to be_nil
  end

  it "denies another team, a disabled supervisor, an invisible grant and an unauthorized actor" do
    member = create(:membership, organization:).account
    manage(:add_member, account_id: member.id)
    create(:project_membership, account: member, project:)
    expect(assign(specialist, lead, actor: member).error.code).to eq("R403-COWORKERS-003")
    other = Coworkers::Teams::Manage.call(account:, organization:, action: :create, name: "Other").value
    foreign = other.roles.create!(organization:, account:, name: "Other", instructions: "Other", role_enabled: true, visibility: "team")
    expect(assign(specialist, foreign)).to be_err
    expect(manage(:disable, puck_id: lead.id)).to be_ok
    expect(assign(specialist, lead)).to be_err
    expect(manage(:revoke, puck_id: reviewer.id, project_id: project.id)).to be_ok
    expect(assign(specialist, reviewer)).to be_err
    expect(chart(member).roles.map(&:name)).to eq([ specialist.name ])
    expect(chart(member).can_manage).to be(false)
  end

  it "clears a reporting line and refuses changes to a suspended role" do
    top = add("Top")
    child = add("Child")
    line = ->(id) { manage(:report_to, puck_id: child.id, supervisor_id: id, expected_version: team.reload.hierarchy_version) }
    expect(line.call(top.id)).to be_ok
    expect(line.call([ top.id ])).to be_err
    expect(line.call("")).to be_ok
    expect(line.call(nil)).to be_ok
    expect(Connections::PuckSupervisor.where(puck_id: child.id)).to be_empty
    expect(manage(:disable, puck_id: child.id)).to be_ok
    expect(line.call(top.id)).to be_err
  end

  it "rolls back a role when any requested project is outside the team" do
    outside = create(:project, organization:)
    result = manage(:add_role, name: "Unsafe", instructions: "Review", project_ids: [ project.id, outside.id ])
    expect(result).to be_err
    expect(team.roles).to be_empty
    expect(team.links.sole.grants).to be_empty
  end

  it "returns responsibility to the requester permanently if a supervisor loses the grant" do
    work = approve(specialist)
    expect(assign(reviewer, lead)).to be_ok
    expect(manage(:disable, puck_id: specialist.id, supervisor_id: lead.id)).to be_ok
    expect(manage(:revoke, puck_id: lead.id, project_id: project.id)).to be_ok
    expect(chart.work.sole).to have_attributes(responsible_name: account.name, reason: "requester")
    expect(chart.roles.find { |item| item.id == reviewer.id }.supervisor_id).to be_nil
    expect(manage(:grant, puck_id: lead.id, project_id: project.id)).to be_ok
    expect(chart.work.sole).to have_attributes(responsible_name: account.name, reason: "requester")
    expect(work.reload.responsible_puck_id).to be_nil
    expect(claim(work)).to be_err
  end

  it "does not revive a former mandate after unlinking and relinking the project" do
    work = approve(specialist)
    expect(manage(:disable, puck_id: specialist.id, supervisor_id: lead.id)).to be_ok
    expect(manage(:unlink, project_id: project.id)).to be_ok
    expect(chart.projects).to be_empty
    expect(chart.work).to be_empty
    expect(work.reload.responsible_puck_id).to be_nil
    expect(manage(:link, project_id: project.id)).to be_ok
    expect(manage(:grant, puck_id: specialist.id, project_id: project.id)).to be_ok
    expect(manage(:grant, puck_id: lead.id, project_id: project.id)).to be_ok
    expect(chart.work).to be_empty
    expect(claim(work)).to be_err
  end

  it "requires supervisor coverage before extending the project grants and rejects outdated forms" do
    expect(assign(specialist, lead)).to be_ok
    version = chart.version
    another = create(:project, organization:)
    manage(:link, project_id: another.id)
    expect(manage(:grant, puck_id: specialist.id, project_id: another.id)).to be_err
    expect(specialist.grants.count).to eq(1)
    expect(manage(:grant, puck_id: lead.id, project_id: another.id)).to be_ok
    expect(manage(:grant, puck_id: specialist.id, project_id: another.id)).to be_ok
    expect(manage(:disable, puck_id: specialist.id, expected_version: version)).to be_err
    expect(specialist.reload.role_enabled).to be(true)
  end

  it "removes hidden projects, work and counts from a manager who has lost visibility" do
    assignment = approve(specialist)
    Connections::Membership.find_by!(organization:, account:).update!(role: :member)
    Authorization::AccountPermission.create!(account:, organization:, permission_key: "organization.manage", effect: :allow)
    expect(chart.projects).to be_empty
    expect(chart.work).to be_empty
    expect(chart.roles).to be_empty
    expect(manage(:disable, puck_id: specialist.id)).to be_err
    expect(assignment.reload.handoff_reason).to be_nil
  end

  it "requires access to the previous supervisor before moving or suspending a subordinate" do
    restricted = create(:project, organization:)
    manage(:link, project_id: restricted.id)
    manager = manage(:add_role, name: "Sensitive", instructions: "Review", project_ids: [ project.id, restricted.id ]).value
    expect(assign(specialist, manager)).to be_ok
    Connections::Membership.find_by!(organization:, account:).update!(role: :member)
    Authorization::AccountPermission.create!(account:, organization:, permission_key: "organization.manage", effect: :allow)
    create(:project_membership, account:, project:)
    expect(assign(specialist, nil)).to be_err
    expect(manage(:disable, puck_id: specialist.id, supervisor_id: "")).to be_err
    expect(chart.roles.map(&:can_edit)).to eq([ false, false ])
    expect(specialist.reload.role_enabled).to be(true)
  end
end
