# frozen_string_literal: true

require "rails_helper"
require "timeout"

RSpec.describe Coworkers::Assignments::Claim, "PostgreSQL contention" do
  self.use_transactional_tests = false

  let(:organization) { create(:organization) }
  let(:account) { create(:account).tap { |a| create(:membership, organization:, account: a, role: :owner) } }
  let(:project) { create(:project, organization:, key: "PCK") }
  let!(:repository) { create(:github_repository, project:) }
  let!(:ticket) { create(:ticket, :agent_workable, organization:, project:, reporter: account, reviewer: account, with_agent_workflow: true) }
  let(:puck) { Coworkers::Puck.create!(organization:, account:, name: "Review", instructions: "Inspect") }
  let(:run) do
    puck.runs.create!(kind: "chat", status: "completed", input: "Check", account:,
                      scope: Coworkers::Scope.capture(account:, organization:, puck:))
  end
  let(:service_account) do
    create(:account, :service).tap do |actor|
      create(:membership, organization:, account: actor)
      create(:project_membership, account: actor, project:)
    end
  end
  let!(:host) do
    create(:agent_host, organization:, service_account:, last_heartbeat_at: Time.current,
                        repositories: [ project.key ], runtimes: [ { "name" => "claude", "present" => true } ])
  end

  def confirm(destination, version)
    payload = { ticket_id: ticket.id, project_id: project.id, destination:, execution_version: version,
                expires_at: 1.hour.from_now.iso8601 }
    proposal = run.action_proposals.create!(organization:, account:, kind: :start_agent_work, payload:)
    expect(Assistant::Proposals::Confirm.call(proposal:, account:, organization:)).to be_ok
    proposal.id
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

  def acquire(holder)
    params = { ticket: ticket.code, run_id: SecureRandom.uuid, ttl_seconds: 45 }
    params.merge!(agent: "triage", host_id: holder.id) if holder.host?
    Agents::Leases::Acquire.call(organization:, ticket_reference: ticket.code, holder:, params:)
  end

  after do
    # This isolated spec never dispatches anything. Clear only its own test reservation before cleanup.
    ticket.reload.update!(execution_claim_id: nil, execution_claim_until: nil)
    run.destroy!
    puck.reload.destroy!
    ticket.destroy!
    organization.reload.destroy!
    service_account.reload.destroy!
    account.reload.destroy!
  end

  it "lets only one of two Mac requests win against direct host and account claims" do
    id = confirm("puckies", 0)
    mac = lambda do
      described_class.call(organization:, account:, ticket_id: ticket.id, proposal_id: id,
                           version: 1, attempt_id: SecureRandom.uuid)
    end
    results = compete(mac, mac, -> { acquire(Agents::Leases::Holder.host(host)) },
                      -> { acquire(Agents::Leases::Holder.account(account)) })
    expect(results.last(2)).to all(be_err)
    winner = results.select(&:ok?).sole
    expect(ticket.reload.execution_claim_id).to eq(winner.value.attempt_id)
    expect(Agents::Lease.where(ticket:)).to be_empty
    expect(Agents::LimitReservation.where(organization:)).to be_empty
    expect(ticket.agent_workflow.attempts).to be_empty
  end

  it "serializes competing proposals from different rows with one version" do
    choices = %w[puckies automator].map do |destination|
      payload = { ticket_id: ticket.id, project_id: project.id, destination:, execution_version: 0,
                  expires_at: 1.hour.from_now.iso8601 }
      run.action_proposals.create!(organization:, account:, kind: :start_agent_work, payload:)
    end
    requests = choices.map do |choice|
      -> { Assistant::Proposals::Confirm.call(proposal: choice, account:, organization:) }
    end
    results = compete(*requests)
    accepted = results.select(&:ok?).sole
    expect(ticket.reload.execution_version).to eq(1)
    expect(ticket.execution_proposal_id).to eq(accepted.value.id)
    expect(ticket.execution_destination).to eq(accepted.value.payload.fetch("destination"))
    expect(Agents::Lease.where(ticket:)).to be_empty
  end

  it "returns one durable result to concurrent confirmations of the same decision" do
    payload = { ticket_id: ticket.id, project_id: project.id, destination: "puckies", execution_version: 0,
                expires_at: 1.day.from_now.iso8601 }
    proposal = run.action_proposals.create!(organization:, account:, kind: :start_agent_work, payload:)
    approve = -> { Assistant::Proposals::Confirm.call(proposal:, account:, organization:) }
    results = compete(approve, approve)
    expect(results).to all(be_ok)
    assignment = Coworkers::Assignment.where(ticket_id: ticket.id).sole
    expect(assignment.events.pluck(:kind)).to eq([ "approved" ])
    expect(ticket.reload.execution_version).to eq(1)
  end

  it "serializes cancellation with admission and records only the winner" do
    id = confirm("puckies", 0)
    assignment = Coworkers::Assignment.find_by!(proposal_id: id)
    mac = lambda do
      described_class.call(organization:, account:, ticket_id: ticket.id, proposal_id: id,
                           version: 1, attempt_id: SecureRandom.uuid)
    end
    cancel = -> { Coworkers::Assignments::Cancel.call(organization:, account:, puck:, id: assignment.id) }
    outcomes = compete(cancel, mac)
    expect(outcomes.count(&:ok?)).to eq(1)
    expected = outcomes.first.ok? ? "cancelled" : "reserved"
    expect(assignment.reload.status).to eq(expected)
    expect(assignment.events.pluck(:kind)).to eq([ "approved", expected ])
    expect(ticket.reload.execution_claim_id).to eq(assignment.events.last.attempt_id)
  end

  it "returns the same local receipt and one assignment to concurrent callers" do
    source = run
    prepare = -> { Coworkers::Assignments::Prepare.call(organization:, account:, run_id: source.id, ticket_id: ticket.id) }
    first, second = compete(prepare, prepare)
    expect(first).to be_ok
    expect(second.value).to eq(first.value)
    expect(source.action_proposals.count).to eq(1)
    approve = -> { Coworkers::Assignments::Approve.call(organization:, account:, receipt: first.value) }
    expect(compete(approve, approve)).to all(be_ok)
    expect(Coworkers::Assignment.where(ticket_id: ticket.id).sole.events.pluck(:kind)).to eq([ "approved" ])
    expect(ticket.reload.execution_claim_id).to be_nil
  end

  it "invalidates a signed selection after routing away and back" do
    token = Agents::TicketQueues::Selection.issue(ticket:, host:, estimated_cost: "1.0000")
    confirm("puckies", 0)
    confirm("automator", 1)
    result = Agents::TicketQueues::Claim.call(organization:, host:, selection_token: token,
      params: { host_id: host.id, run_id: "stale", ttl_seconds: Agents::PhaseProfile.fetch("triage").ttl })
    expect(result.error.code).to eq("R409-QUEUE-001")
    expect(Agents::LimitReservation.where(organization:)).to be_empty
    expect(ticket.agent_workflow.attempts).to be_empty
    expect(Agents::Lease.where(ticket:)).to be_empty
  end
end
