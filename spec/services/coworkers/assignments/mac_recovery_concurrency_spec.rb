# frozen_string_literal: true

require "rails_helper"
require "timeout"

RSpec.describe "Competing Mac controls" do
  self.use_transactional_tests = false

  let!(:organization) { create(:organization) }
  let!(:account) { create(:membership, organization:, role: :owner).account }
  let!(:project) { create(:project, organization:) }
  let!(:ticket) { create(:ticket, :agent_workable, organization:, project:, with_agent_workflow: true) }
  let!(:puck) { Coworkers::Puck.create!(organization:, account:, name: "Reader", instructions: "Review") }
  let!(:run) do
    puck.runs.create!(kind: "chat", status: "completed", input: "Review", account:,
                      scope: Coworkers::Scope.capture(account:, organization:, puck:))
  end
  let!(:device) { Coworkers::MacPairing.new(account:, organization:, token: SecureRandom.hex(32)).pair(confirmed: true).value.device }
  let!(:attempt) { SecureRandom.uuid }

  around do |example|
    previous = ENV["COWORKERS_ENABLED"]
    ENV["COWORKERS_ENABLED"] = "true"
    example.run
  ensure
    ENV["COWORKERS_ENABLED"] = previous
  end

  before do
    receipt = Coworkers::Assignments::Prepare.call(organization:, account:, run_id: run.id, ticket_id: ticket.id, check: "bundle_v1").value
    expect(Coworkers::Assignments::Approve.call(organization:, account:, receipt:)).to be_ok
    @record = Coworkers::Assignment.find_by!(ticket_id: ticket.id)
    @fields = { assignment_id: @record.id, version: @record.version, attempt_id: attempt }
  end

  after do
    ticket.reload.update!(execution_claim_id: nil, execution_claim_until: nil)
    run.destroy!
    device.destroy!
    puck.reload.destroy!
    ticket.destroy!
    organization.reload.destroy!
    account.reload.destroy!
  end

  def dispatch(operation, **attributes)
    device_id = device.id
    Coworkers::Device.transaction do
      mac = Coworkers::Device.macs.live.lock.find(device_id)
      Coworkers::Assignments::Dispatch.call(device: mac, operation:, input: @fields.merge(attributes).stringify_keys)
    end
  end

  def request_stop(attempt_id = attempt)
    Coworkers::Assignments::RequestStop.call(organization:, account:, **@fields, attempt_id:)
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

  def reserve
    expect(dispatch(:claim)).to be_ok
    @record.events.where(kind: "reserved").update_all(created_at: Agents::Leases::Clock.current - 16.seconds)
    expect(dispatch(:renew)).to be_ok
  end

  it "serializes cancellation of a waiting assignment against its initial claim" do
    claim, cancel = compete(-> { dispatch(:claim) }, -> { request_stop(nil) })
    expect([ claim, cancel ].count(&:ok?)).to eq(1)
    expect(@record.reload.status).to eq(claim.ok? ? "reserved" : "cancelled")
    expect(ticket.reload.execution_claim_id).to eq(claim.ok? ? attempt : nil)
    expect(@record.events.size).to eq(2)
  end

  it "commits a single delivery or a pending stop, never both" do
    reserve
    delivery, intent = compete(-> { dispatch(:deliver, outcome: "passed") }, -> { request_stop })
    expect([ delivery, intent ].count(&:ok?)).to eq(1)
    expect(@record.reload.stop_requested_at.present?).to eq(intent.ok?)
    expect(ticket.reload.execution_claim_id).to eq(intent.ok? ? attempt : nil)
    if delivery.ok?
      result = dispatch(:recover, phase: "after_effect")
      expect(result.value.fetch(:proof)).to eq(delivery.value)
    else
      expect(dispatch(:recover, phase: "after_effect").value.fetch(:status)).to eq("stop_requested")
      expect(dispatch(:stop, phase: "after_effect")).to be_ok
    end
    expect(@record.reload.events.pluck(:kind)).to eq([ "approved", "reserved", delivery.ok? ? "delivered" : "stopped" ])
    expect(ticket.reload.execution_claim_id).to be_nil
  end

  it "makes repeated offline stop acknowledgements idempotent and keeps later delivery fenced" do
    reserve
    stop = -> { dispatch(:stop, phase: "before_effect") }
    results = compete(stop, stop)
    expect(results).to all(be_ok)
    expect(results.map(&:value).uniq.size).to eq(1)
    expect(@record.reload.events.pluck(:kind)).to eq(%w[approved reserved stopped])
    expect(dispatch(:deliver, outcome: "passed")).to be_err
    expect(ticket.reload.execution_claim_id).to be_nil
  end
end
