# frozen_string_literal: true

require "rails_helper"
require "timeout"
require_relative "examples"

RSpec.describe "Competing plan decisions" do
  self.use_transactional_tests = false
  include_context "local plan operator"

  before do
    @plan = prepare.value
    @attempt_id = attempt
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

  it "serializes a changed scope and a decision on the previous version" do
    approval, revision = compete(-> { decide(@plan, source: "mac") }, -> { prepare(**documents) })
    expect([ approval, revision ].count(&:ok?)).to eq(1)
    if revision.ok?
      expect(Coworkers::PlanBranch.where(ticket_id: ticket.id).order(:version).pluck(:status)).to eq(%w[superseded pending])
      expect(decide(@plan)).to be_err
      expect(Coworkers::Assignment.exists?(ticket_id: ticket.id)).to be(false)
    else
      expect(branch.status).to eq("approved")
      expect(assignment.events.pluck(:kind)).to eq([ "approved" ])
    end
  end

  it "keeps a single decision when a rejection races an approval" do
    approval, rejection = compete(-> { decide(@plan) }, -> { decide(@plan, decision: "reject", source: "mac") })
    expect([ approval, rejection ].count(&:ok?)).to eq(1)
    expect(branch.status).to eq(approval.ok? ? "approved" : "rejected")
    expect(Coworkers::Assignment.where(ticket_id: ticket.id).count).to eq(approval.ok? ? 1 : 0)
  end

  it "cancels before the first claim or requires an explicit stop before release" do
    expect(decide(@plan)).to be_ok
    claim, revoke = compete(-> { dispatch(:claim) }, -> { decide(@plan, decision: "revoke") })
    expect(revoke).to be_ok
    expect(branch.status).to eq("revoked")
    expect(dispatch(:claim)).to be_err
    if claim.ok?
      expect(ticket.reload.execution_claim_id).to eq(@attempt_id)
      expect(assignment.stop_requested_at).to be_present
      expect(dispatch(:recover, phase: "before_effect").value.fetch(:status)).to eq("stop_requested")
      expect(dispatch(:stop, phase: "before_effect")).to be_ok
    else
      expect(assignment.status).to eq("cancelled")
    end
    expect(ticket.reload.execution_claim_id).to be_nil
  end
end
