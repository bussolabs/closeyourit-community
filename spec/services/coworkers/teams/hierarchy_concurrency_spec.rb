# frozen_string_literal: true

require "rails_helper"
require "timeout"

RSpec.describe "Concurrent reporting changes" do
  self.use_transactional_tests = false

  let!(:organization) { create(:organization) }
  let!(:account) { create(:membership, organization:, role: :owner).account }
  let!(:second) { create(:membership, organization:).account }
  let!(:project) { create(:project, organization:) }
  let!(:team) { Coworkers::Teams::Manage.call(account:, organization:, action: :create, name: "Team").value }

  def change(action, actor: account, **args)
    Coworkers::Teams::Manage.call(organization:, account: actor, team_id: team.id, action:, **args)
  end

  before do
    create(:project_membership, account: second, project:)
    Authorization::AccountPermission.create!(account: second, organization:, permission_key: "organization.manage", effect: :allow)
    change(:add_member, account_id: second.id)
    change(:link, project_id: project.id)
    @left, @right = %w[Lead Specialist].map do |name|
      change(:add_role, name:, instructions: "Review", project_ids: [ project.id ]).value
    end
  end

  after do
    Connections::PuckSupervisor.where(puck_id: team.roles.select(:id)).delete_all
    @ticket&.reload&.update!(execution_claim_id: nil, execution_claim_until: nil)
    @run&.destroy!
    @ticket&.destroy!
    team.roles.reload.destroy_all
    team.reload.destroy!
    organization.reload.destroy!
    second.reload.destroy!
    account.reload.destroy!
  end

  def compete(*requests)
    ready = Queue.new
    start = Queue.new
    threads = requests.map do |request|
      Thread.new do
        ApplicationRecord.connection_pool.with_connection do
          ready << true
          start.pop
          request.call
        end
      end
    end
    Timeout.timeout(20) do
      requests.size.times { ready.pop }
      requests.size.times { start << true }
      threads.map(&:value)
    end
  ensure
    threads.each do |thread|
      thread.kill if thread.alive?
      thread.join
    end
  end

  it "accepts just one of opposite assignments by different managers" do
    expected_version = team.reload.hierarchy_version
    results = compete(
      -> { change(:report_to, puck_id: @left.id, supervisor_id: @right.id, expected_version:) },
      -> { change(:report_to, actor: second, puck_id: @right.id, supervisor_id: @left.id, expected_version:) }
    )
    expect(results.count(&:ok?)).to eq(1)
    expect(results.find(&:err?).error.code).to eq("R409-COWORKERS-006")
    expect(Connections::PuckSupervisor.where(puck_id: team.roles.select(:id)).count).to eq(1)
  end

  def prepare_proposal
    @ticket = create(:ticket, :agent_workable, organization:, project:, with_agent_workflow: true)
    mandate = { "listed" => true, "project_ids" => [ project.id ] }
    scope = Coworkers::Scope.capture(account:, organization:, puck: @right, project_id: project.id, mandate:)
    @run = @right.runs.create!(kind: "chat", status: "completed", input: "Review", account:, scope:)
    payload = { ticket_id: @ticket.id, project_id: project.id, destination: "puckies", execution_version: 0,
                expires_at: 1.day.from_now.iso8601 }
    @run.action_proposals.create!(organization:, account:, kind: :start_agent_work, payload:)
  end

  it "either stops a new approval or hands off the newly approved responsibility" do
    proposal = prepare_proposal
    approved, disabled = compete(
      -> { Assistant::Proposals::Confirm.call(proposal:, account:, organization:) },
      -> { change(:disable, actor: second, puck_id: @right.id, supervisor_id: @left.id) }
    )
    expect(disabled).to be_ok
    work = Coworkers::Assignment.where(ticket_id: @ticket.id)
    if approved.ok?
      expect(work.sole.responsible_puck_id).to eq(@left.id)
    else
      expect(work).to be_empty
    end
    expect(@ticket.reload.execution_claim_id).to be_nil
  end

  it "cannot transfer a reserved job or admit a suspended role" do
    proposal = prepare_proposal
    expect(Assistant::Proposals::Confirm.call(proposal:, account:, organization:)).to be_ok
    claimed, disabled = compete(
      lambda do
        Coworkers::Assignments::Claim.call(account:, organization:, ticket_id: @ticket.id, proposal_id: proposal.id,
                                          version: 1, attempt_id: SecureRandom.uuid)
      end,
      -> { change(:disable, actor: second, puck_id: @right.id, supervisor_id: @left.id) }
    )
    expect([ claimed, disabled ].count(&:ok?)).to eq(1)
    work = Coworkers::Assignment.find_by!(ticket_id: @ticket.id)
    expect(work.status).to eq(claimed.ok? ? "reserved" : "waiting")
    expect(work.responsible_puck_id).to eq(claimed.ok? ? nil : @left.id)
    expect(@right.reload.role_enabled).to eq(claimed.ok?)
  end
end
