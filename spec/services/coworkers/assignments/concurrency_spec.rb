# frozen_string_literal: true

require "rails_helper"
require "timeout"

RSpec.describe Coworkers::Assignments::Claim, "PostgreSQL contention" do
  self.use_transactional_tests = false

  let(:organization) { create(:organization) }
  let(:account) { create(:account).tap { |a| create(:membership, organization:, account: a, role: :owner) } }
  let(:project) { create(:project, organization:, key: "PCK") }
  let!(:ticket) { create(:ticket, organization:, project:, reporter: account, reviewer: account) }
  let(:puck) { Coworkers::Puck.create!(organization:, account:, name: "Review", instructions: "Inspect") }
  let(:run) do
    puck.runs.create!(kind: "chat", status: "completed", input: "Check", account:,
                      scope: Coworkers::Scope.capture(account:, organization:, puck:))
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

  after do
    # This isolated spec never dispatches anything. Clear only its own test reservation before cleanup.
    ticket.reload.update!(execution_claim_id: nil, execution_claim_until: nil)
    run.destroy!
    puck.reload.destroy!
    ticket.destroy!
    organization.reload.destroy!
    account.reload.destroy!
  end

  it "lets only one of two Mac requests win, and nobody take charge of the ticket meanwhile" do
    id = confirm("puckies", 0)
    mac = lambda do
      described_class.call(organization:, account:, ticket_id: ticket.id, proposal_id: id,
                           version: 1, attempt_id: SecureRandom.uuid)
    end
    person = Ticketing::Ticket.find(ticket.id)
    results = compete(mac, mac, -> { Ticketing::Leases::Acquire.call(ticket: person, account:, run_id: "web", ttl_seconds: 45) })
    expect(results.last).to be_err
    winner = results.select(&:ok?).sole
    expect(ticket.reload.execution_claim_id).to eq(winner.value.attempt_id)
    expect(ticket.lease).to be_nil
  end

  it "serializes competing proposals from different rows with one version" do
    choices = %w[puckies manual].map do |destination|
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
end
