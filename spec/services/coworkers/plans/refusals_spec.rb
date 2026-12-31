# frozen_string_literal: true

require "rails_helper"
require_relative "examples"

RSpec.describe "Refused local plans" do
  include_context "local plan operator"

  def codes(*results) = results.map { |result| result.err? && result.error.status }

  def expire(time) = Coworkers::PlanBranch.where(id: branch.id).update_all(expires_at: time)

  describe "preparation" do
    it "refuses unreadable references and work that is not finished or already assigned" do
      expect(codes(prepare(run_id: "1"), prepare(ticket_id: nil))).to all(eq(:unprocessable_content))
      expect(prepare(ticket_id: SecureRandom.uuid)).to be_err
      run.update!(status: "running")
      expect(prepare).to be_err
      run.update!(status: "completed")
      expect(decide(prepare.value)).to be_ok
      expect(codes(prepare)).to eq([ :conflict ])
    end

    it "refuses a run started by a background channel and a ticket nobody may work on" do
      run.update!(channel: "slack")
      expect(prepare).to be_err
      run.update!(channel: "web")
      project.update!(paused: true)
      expect(codes(prepare)).to eq([ :conflict ])
    end

    it "issues a new version when the earlier one has expired" do
      first = prepare.value
      expire(1.minute.ago)
      expect(prepare.value["version"]).to eq(first["version"] + 1)
    end
  end

  describe "decision" do
    let(:plan) { prepare.value }

    it "refuses unknown decisions, sources and malformed selections" do
      expect(decide(plan, decision: "force")).to be_err
      expect(decide(plan, source: "telegram")).to be_err
      expect(decide).to be_err
      [ { "id" => "x" }, { "version" => 0 }, { "digest" => 1 }, { "digest" => "short" } ].each do |change|
        expect(codes(decide(plan.merge(change)))).to eq([ :unprocessable_content ])
      end
      expect(decide(plan.merge("id" => SecureRandom.uuid))).to be_err
      expect(branch.status).to eq("pending")
    end

    it "keeps one decision to the work of one conversation" do
      other = puck.runs.create!(kind: "chat", status: "completed", input: "Other", account:,
                                scope: Coworkers::Scope.capture(account:, organization:, puck:))
      expect(codes(decide(plan, prepare(work, run_id: other.id).value))).to eq([ :unprocessable_content ])
    end

    it "refuses a late, superseded, replaced or withdrawn plan" do
      plan
      expect(prepare(**documents)).to be_ok
      expect(codes(decide(plan))).to eq([ :conflict ])
      expire(1.minute.ago)
      expect(codes(decide(branch.snapshot))).to eq([ :conflict ])
      expire(1.hour.from_now)
      branch.proposal.update!(payload: branch.proposal.payload.merge("plan_id" => SecureRandom.uuid))
      expect(codes(decide(branch.snapshot))).to eq([ :conflict ])
      branch.proposal.destroy!
      expect(codes(decide(branch.snapshot))).to eq([ :conflict ])
      expect(Coworkers::Assignment.where(ticket_id: ticket.id)).to be_empty
    end

    it "only revokes an approved plan whose work can still be stopped" do
      expect(codes(decide(plan, decision: "revoke"))).to eq([ :conflict ])
      expect(decide(plan)).to be_ok
      ticket.reload.update_columns(execution_version: 9)
      expect(codes(decide(plan, decision: "revoke"))).to eq([ :conflict ])
      expect(branch.status).to eq("approved")
    end
  end

  describe "work on the Mac" do
    before { decide(prepare.value) }

    def recovery(operation, phase: "before_effect", **changes)
      input = { "assignment_id" => assignment.id, "version" => assignment.version, "attempt_id" => attempt, "phase" => phase, **changes.stringify_keys }
      Coworkers::Assignments::Recovery.call(device:, operation:, input:)
    end

    def stop(**changes)
      Coworkers::Assignments::RequestStop.call(account:, organization:, assignment_id: assignment.id, version: assignment.version, attempt_id: nil, **changes)
    end

    it "refuses malformed recovery requests and a different version" do
      expect(recovery(:deliver)).to be_err
      expect(recovery(:recover, phase: "guess")).to be_err
      expect(recovery(:recover, version: "1")).to be_err
      expect(recovery(:recover, attempt_id: "x")).to be_err
      expect(recovery(:recover, version: 9)).to be_err
      expect(recovery(:recover, assignment_id: SecureRandom.uuid)).to be_err
    end

    it "explains a wait and lets a local stop cancel it once" do
      expect(recovery(:recover, phase: "after_effect")).to be_err
      expect(recovery(:recover).value[:status]).to eq("waiting")
      expect(recovery(:stop).value[:status]).to eq("stopped")
      expect(recovery(:stop).value[:status]).to eq("stopped")
      expect(assignment.status).to eq("cancelled")
    end

    it "refuses to cancel a wait whose ticket moved elsewhere" do
      ticket.reload.update_columns(execution_destination: "manual")
      expect(recovery(:stop)).to be_err
      expect(assignment.status).to eq("waiting")
    end

    it "keeps a stop bound to its attempt and phase" do
      expect(dispatch(:claim)).to be_ok
      expect(recovery(:stop, attempt_id: SecureRandom.uuid)).to be_err
      expect(recovery(:stop, phase: "after_effect").value[:status]).to eq("stopped")
      expect(recovery(:stop)).to be_err
      expect(recovery(:stop, phase: "after_effect").value[:status]).to eq("stopped")
    end

    it "never resumes once the outcome became uncertain" do
      expect(dispatch(:claim)).to be_ok
      expect(recovery(:recover, phase: "after_effect").value[:status]).to eq("deliver")
      expect(recovery(:recover).value[:status]).to eq("review")
      expect(recovery(:recover, phase: "after_effect").value[:status]).to eq("review")
      expect(Coworkers::Assignments::MacControls.call(account:, organization:).value.rows.sole.status).to eq("review")
      expect(reason).to eq("reconciliation_required")
    end

    it "acknowledges a repeated stop and refuses unreadable ones" do
      expect(stop(assignment_id: "x")).to be_err
      expect(stop(attempt_id: 1)).to be_err
      expect(stop(version: 9)).to be_err
      expect(dispatch(:claim)).to be_ok
      2.times { expect(stop(attempt_id: attempt)).to be_ok }
      expect(reason).to eq("stop_requested")
    end

    def reason(now: Agents::Leases::Clock.current)
      Coworkers::Assignments::Presentation.new(now:).summary(assignment).fetch(:reason)
    end

    it "names why work is not moving" do
      expect(reason(now: 2.days.from_now)).to eq("mandate_expired")
      run.update!(stop_requested: true)
      expect(reason).to eq("stopped")
      run.update!(stop_requested: false)
      expect(dispatch(:claim)).to be_ok
      expect(reason(now: 2.days.from_now)).to eq("reconciliation_required")
      detail = Coworkers::Assignments::Presentation.new.detail(assignment)
      expect(detail).to include(:renewals, :current_deadline)
      expect(detail).not_to include(:proof, :stop_requested_at, :recovery_phase)
    end
  end
end
