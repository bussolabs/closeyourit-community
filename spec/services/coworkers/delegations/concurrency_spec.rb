# frozen_string_literal: true

require "rails_helper"
require "timeout"
require_relative "examples"

RSpec.describe "Competing handoff events" do
  self.use_transactional_tests = false
  include_context "approved team handoff"

  before do
    @work = approve_handoff
    @attempt = attempt
  end

  after do
    next unless @work

    ticket.reload.update!(execution_claim_id: nil, execution_claim_until: nil)
    @other&.reload&.update!(execution_claim_id: nil, execution_claim_until: nil)
    Coworkers::Room.where(organization:).each(&:destroy!)
    run.destroy!
    device.destroy!
    Connections::PuckSupervisor.where(puck_id: team.roles.select(:id)).delete_all
    team.roles.reload.destroy_all
    team.reload.destroy!
    puck.reload.destroy!
    ticket.destroy!
    @other&.destroy!
    organization.reload.destroy!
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

  def poll
    Coworkers::Device.transaction do
      target = Coworkers::Device.macs.live.lock.find(device.id)
      Coworkers::Assignments::Dispatch.call(device: target, operation: :events, input: {}).value.fetch(:events)
    end
  end

  it "admits the leader only once and keeps the slot away from a simultaneous ordinary task" do
    @other = work
    expect(decide(prepare(@other).value)).to be_ok
    expect(compete(-> { poll }, -> { poll }).flatten.map { |item| item[:assignment_id] }).to eq([ @work.id, @work.id ])
    expect(delegation.offers).to eq(1)
    child, ordinary = compete(-> { dispatch(:claim) }, -> { dispatch(:claim, @other, attempt_id: SecureRandom.uuid) })
    expect(child).to be_ok
    expect(ordinary).to be_err
    expect(ticket.reload.execution_claim_id).to eq(@attempt)
    expect(@other.reload.execution_claim_id).to be_nil
    expect(Coworkers::Limits.reservations(organization)).to eq(1)
  end

  it "serializes revocation against the handoff and never resumes a cancelled branch" do
    expect(poll.sole[:assignment_id]).to eq(@work.id)
    claim, withdrawn = compete(-> { dispatch(:claim) }, -> { decide(handoff_plan, decision: "revoke") })
    expect(withdrawn).to be_ok
    if claim.ok?
      expect(assignment.stop_requested_at).to be_present
      expect(dispatch(:stop, phase: "before_effect")).to be_ok
    else
      expect(assignment.status).to eq("cancelled")
    end
    expect(Coworkers::Limits.reservations(organization)).to eq(0)
    expect(delegation.resumed_at).to be_nil
    expect(dispatch(:claim)).to be_err
  end

  it "persists one reply even when the proof is concurrently retried" do
    expect(poll.sole[:assignment_id]).to eq(@work.id)
    expect(dispatch(:claim)).to be_ok
    assignment.events.where(kind: "reserved").update_all(created_at: Agents::Leases::Clock.current - 16.seconds)
    expect(dispatch(:renew)).to be_ok
    request = -> { dispatch(:deliver, outcome: "passed") }
    answers = compete(request, request)
    expect(answers).to all(be_ok)
    expect(answers.map(&:value).uniq.sole.as_json).to eq(delegation.proof)
    expect(assignment.events.pluck(:kind)).to eq(%w[approved reserved delivered])
    expect(Coworkers::Limits.reservations(organization)).to eq(0)
  end
end
