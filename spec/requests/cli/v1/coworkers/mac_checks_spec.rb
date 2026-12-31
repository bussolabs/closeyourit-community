# frozen_string_literal: true

require "rails_helper"

RSpec.describe "Authorized Mac checks", type: :request do
  let(:organization) { create(:organization) }
  let(:account) { create(:membership, organization:, role: :owner).account }
  let(:project) { create(:project, organization:) }
  let!(:ticket) { create(:ticket, :agent_workable, organization:, project:, with_agent_workflow: true) }
  let(:puck) { Coworkers::Puck.create!(organization:, account:, name: "Reader", instructions: "Review") }
  let(:run) do
    puck.runs.create!(kind: "chat", status: "completed", input: "Private", account:,
                      scope: Coworkers::Scope.capture(account:, organization:, puck:))
  end
  let(:headers) do
    token = Accounts::ApiTokens::Issue.call(account:, organization:, name: "Mac check").value.fetch(:secret)
    { "Authorization" => "Bearer #{token}" }
  end
  let(:secret) { SecureRandom.hex(32) }
  let(:pairing) { Coworkers::MacPairing.new(account:, organization:, token: secret) }
  let!(:device) { pairing.pair(confirmed: true).value.device }
  let(:attempt) { SecureRandom.uuid }
  let(:assignment) { Coworkers::Assignment.sole }
  let(:fields) { { assignment_id: assignment.id, version: assignment.version, attempt_id: attempt } }

  around do |example|
    previous = ENV["COWORKERS_ENABLED"]
    ENV["COWORKERS_ENABLED"] = "true"
    host! "127.0.0.1"
    example.run
  ensure
    ENV["COWORKERS_ENABLED"] = previous
  end

  def authorize_check(check: "bundle_v1")
    receipt = Coworkers::Assignments::Prepare.call(organization:, account:, run_id: run.id, ticket_id: ticket.id, check:).value
    expect(Coworkers::Assignments::Approve.call(organization:, account:, receipt:)).to be_ok
    receipt
  end

  def request_check(operation, values = {}, mac: device, token: secret, status: :ok)
    post "/cli/v1/coworkers/macs/#{mac.id}/#{operation}", params: { device_token: token, **values }, headers:, as: :json
    expect(response).to have_http_status(status)
    response.parsed_body["data"]
  end

  def control(assignment_id: assignment.id, version: assignment.version, attempt_id: attempt)
    Coworkers::Assignments::RequestStop.call(organization:, account:, assignment_id:, version:, attempt_id:)
  end

  def controls(actor = account)
    Coworkers::Assignments::MacControls.call(organization:, account: actor).value.rows
  end

  def renew_check
    assignment.events.where(kind: "reserved").update_all(created_at: Agents::Leases::Clock.current - 16.seconds)
    request_check("renew", fields)
  end

  def recover(phase = "before_effect", **options)
    request_check("recover", fields.merge(phase:), **options)
  end

  def stop(phase = "before_effect", **options)
    request_check("stop", fields.merge(phase:), **options)
  end

  it "distinguishes a missing claim from a lost reply and never extends a lease on recovery" do
    authorize_check
    expect(recover.fetch("status")).to eq("waiting")
    expect(assignment.reload.status).to eq("waiting")
    receipt = request_check("claim", fields)
    deadline = ticket.reload.execution_claim_until
    result = recover
    expect(result).to include("status" => "resume", "attempt_id" => attempt, "renewals" => 0, "check" => "bundle_v1")
    expect(result.fetch("remaining_ms")).to be_between(1, receipt.fetch("remaining_ms"))
    expect(ticket.reload.execution_claim_until).to eq(deadline)
    expect(assignment.events.pluck(:kind)).to eq(%w[approved reserved])
  end

  it "can reconcile a saved effect and a lost delivery reply without repeating the action" do
    authorize_check
    request_check("claim", fields)
    renew_check
    expect(recover("after_effect")).to include("status" => "deliver", "renewals" => 1)
    request_check("claim", fields, status: :conflict)
    proof = request_check("deliver", fields.merge(outcome: "passed"))
    expect(recover("after_effect")).to include("status" => "delivered", "proof" => proof)
    expect(stop("after_effect")).to include("status" => "delivered", "proof" => proof)
    expect(control).to be_err
    expect(assignment.reload.events.pluck(:kind)).to eq(%w[approved reserved delivered])
  end

  it "retains capacity while a web stop is pending and confirms only once after the Mac responds" do
    authorize_check
    request_check("claim", fields)
    renew_check
    expect(control.value.status).to eq("stop_requested")
    requested = assignment.reload.stop_requested_at
    expect(control.value.stop_requested_at).to eq(requested)
    expect(controls.sole).to have_attributes(attempt_id: attempt, status: "stop_requested")
    expect(Coworkers::Limits.reservations(organization)).to eq(1)
    expect(recover.fetch("status")).to eq("stop_requested")
    request_check("renew", fields, status: :conflict)
    request_check("claim", fields, status: :conflict)
    request_check("deliver", fields.merge(outcome: "passed"), status: :conflict)
    expect(stop.fetch("status")).to eq("stopped")
    expect(stop.fetch("status")).to eq("stopped")
    expect(recover.fetch("status")).to eq("stopped")
    expect(control.value.status).to eq("stopped")
    expect(assignment.reload.events.pluck(:kind)).to eq(%w[approved reserved stopped])
    expect(ticket.reload.execution_claim_id).to be_nil
    expect(ticket.execution_destination).to eq("puckies")
    expect(request_check("events").fetch("events")).to be_empty
    request_check("claim", fields, status: :conflict)
  end

  it "keeps uncertain evidence blocked across restarts without surrendering the ticket" do
    authorize_check
    request_check("claim", fields)
    renew_check
    expect(recover("uncertain").fetch("status")).to eq("review")
    expect(controls.sole.status).to eq("review")
    expect(recover.fetch("status")).to eq("review")
    expect(stop("uncertain").fetch("status")).to eq("review")
    expect(stop.fetch("status")).to eq("review")
    request_check("renew", fields, status: :conflict)
    request_check("deliver", fields.merge(outcome: "failed"), status: :conflict)
    expect(ticket.reload.execution_claim_id).to eq(attempt)
    expect(assignment.reload.status).to eq("reserved")
  end

  it "distinguishes terminal stop evidence from a changed journal after a restart" do
    authorize_check
    request_check("claim", fields)
    expect(stop("after_effect").fetch("status")).to eq("stopped")
    stop(status: :conflict)
    recover(status: :conflict)
    expect(recover("after_effect").fetch("status")).to eq("stopped")
    expect(assignment.reload.events.last.reason).to eq("after_effect")
    expect(ticket.reload.execution_claim_id).to be_nil
  end

  it "does not reconcile an already delivered result with incompatible evidence" do
    authorize_check
    request_check("claim", fields)
    renew_check
    proof = request_check("deliver", fields.merge(outcome: "passed"))
    recover(status: :conflict)
    stop("uncertain", status: :conflict)
    expect(recover("after_effect").fetch("proof")).to eq(proof)
  end

  it "preserves personal history but never transfers a revoked reservation to a replacement Mac" do
    authorize_check
    request_check("claim", fields)
    expect(controls.sole).to have_attributes(device_id: device.id, revoked: false)
    pairing.disconnect(device.id)
    token = SecureRandom.hex(32)
    replacement = Coworkers::MacPairing.new(account:, organization:, token:).pair(confirmed: true).value.device
    expect(controls.sole).to have_attributes(device_id: device.id, revoked: true)
    expect(control).to be_err
    expect(assignment.reload.stop_requested_at).to be_nil
    recover(status: :not_found)
    stop(mac: replacement, token:, status: :conflict)
    recover(mac: replacement, token:, status: :conflict)
    expect(ticket.reload.execution_claim_id).to eq(attempt)
  end

  it "does not list a device binding belonging to a different person" do
    authorize_check
    other = create(:membership, organization:, role: :admin).account
    device.update!(account: other)
    expect(controls).to be_empty
    expect(control(attempt_id: nil)).to be_err
    expect(assignment.reload.status).to eq("waiting")
  end

  it "keeps expired attempts fenced until a verified stop and denies new lease identities" do
    authorize_check
    request_check("claim", fields)
    ticket.reload.update!(execution_claim_until: Agents::Leases::Clock.current - 1.second)
    expect(recover.fetch("status")).to eq("review")
    expect(controls.sole.status).to eq("review")
    expect(ticket.reload.execution_claim_id).to eq(attempt)
    request_check("stop", fields.merge(attempt_id: SecureRandom.uuid, phase: "before_effect"), status: :conflict)
    expect(stop.fetch("status")).to eq("stopped")
    expect(ticket.reload.execution_claim_id).to be_nil
    expect(controls.sole.status).to eq("stopped")
  end

  it "rechecks the original mandate and the absolute clock before returning a live lease" do
    authorize_check
    request_check("claim", fields)
    ticket.reload.update!(description: "Scope changed")
    expect(recover.fetch("status")).to eq("review")
    expect(ticket.reload.execution_claim_id).to eq(attempt)
    expect(control.value.status).to eq("stop_requested")
    expect(recover.fetch("status")).to eq("stop_requested")
    expect(stop.fetch("status")).to eq("stopped")
    expect(ticket.reload.execution_destination).to eq("puckies")
  end

  it "shows the absolute expiry even with a later ticket deadline" do
    authorize_check
    request_check("claim", fields)
    assignment.events.where(kind: "reserved").update_all(created_at: Agents::Leases::Clock.current - 5.minutes)
    expect(recover("after_effect").fetch("status")).to eq("review")
    expect(controls.sole.status).to eq("review")
    expect(ticket.reload.execution_claim_id).to eq(attempt)
    expect(stop("after_effect").fetch("status")).to eq("stopped")
  end

  it "lists active checks first with deterministic non-overlapping pages" do
    authorize_check
    active = assignment
    request_check("claim", fields)
    # Each independent fixture has its own approved proposal. Keep the actual list queries guarded.
    allow_n_plus_one do
      20.times do
        item = create(:ticket, :agent_workable, organization:, project:, with_agent_workflow: true)
        receipt = Coworkers::Assignments::Prepare.call(organization:, account:, run_id: run.id, ticket_id: item.id, check: "bundle_v1").value
        expect(Coworkers::Assignments::Approve.call(organization:, account:, receipt:)).to be_ok
      end
    end
    first = Coworkers::Assignments::MacControls.call(organization:, account:).value
    last = Coworkers::Assignments::MacControls.call(organization:, account:, page: 2).value
    expect(first.rows.first.id).to eq(active.id)
    expect(first.rows.length).to eq(20)
    expect(first.more).to be(true)
    expect(last.more).to be(false)
    expect((first.rows + last.rows).map(&:id)).to match_array(Coworkers::Assignment.where(organization:).ids)
  end

  it "rejects malformed or contradictory evidence and prevents an old web form from stopping new work" do
    authorize_check
    request_check("claim", fields)
    expect(control(attempt_id: nil)).to be_err
    expect(control(attempt_id: SecureRandom.uuid)).to be_err
    expect(control(version: assignment.version + 1)).to be_err
    request_check("stop", fields, status: :conflict)
    request_check("recover", fields.merge(phase: "before_effect", input: "extra"), status: :conflict)
    request_check("stop", fields.merge(phase: "after"), status: :conflict)
    request_check("recover", fields.merge(phase: "uncertain", version: 1.0), status: :conflict)
    expect(assignment.reload.stop_requested_at).to be_nil
    renew_check
    expect(recover("after_effect").fetch("status")).to eq("deliver")
    expect(recover.fetch("status")).to eq("review")
    expect(ticket.reload.execution_claim_id).to eq(attempt)
  end

  it "cancels waiting checks before admission and never reopens them on a delayed claim" do
    authorize_check
    expect(controls.sole.status).to eq("waiting")
    expect(control(attempt_id: nil).value.status).to eq("cancelled")
    expect(control(attempt_id: nil).value.status).to eq("cancelled")
    expect(recover.fetch("status")).to eq("stopped")
    request_check("claim", fields, status: :conflict)
    expect(ticket.reload.execution_claim_id).to be_nil
  end

  it "prevents a delayed first claim after a local stop without an earlier reservation" do
    authorize_check
    expect(stop.fetch("status")).to eq("stopped")
    expect(stop.fetch("status")).to eq("stopped")
    request_check("claim", fields, status: :conflict)
    expect(assignment.reload.events.pluck(:kind)).to eq(%w[approved cancelled])
  end

  it "refuses other owners and hides checks after a project or run scope revocation" do
    authorize_check
    request_check("claim", fields)
    other = create(:membership, organization:, role: :admin).account
    expect(controls(other)).to be_empty
    expect(Coworkers::Assignments::RequestStop.call(organization:, account: other, **fields)).to be_err
    run.update!(scope: run.scope.merge("project_ids" => []))
    expect(controls).to be_empty
    expect(control).to be_err
    recover(status: :conflict)
    stop(status: :conflict)
    expect(ticket.reload.execution_claim_id).to eq(attempt)
  end

  it "sends only actionable references and requires the original device and attempt" do
    authorize_check
    expect(request_check("events")).to eq("cursor" => nil, "events" => [ { "assignment_id" => assignment.id, "version" => 1 } ])
    result = request_check("claim", fields)
    expect(result).to include("attempt_id" => attempt, "check" => "bundle_v1", "renewals" => 0)
    expect(result.fetch("remaining_ms")).to be_between(1, 45_000)
    expect(request_check("events").fetch("events")).to be_empty
    expect(request_check("claim", fields).fetch("remaining_ms")).to be <= result.fetch("remaining_ms")
    request_check("claim", fields.merge(attempt_id: SecureRandom.uuid), status: :conflict)
    request_check("renew", fields, status: :conflict)
    request_check("deliver", fields.merge(outcome: "passed"), status: :conflict)
    expect(assignment.events.pluck(:kind)).to eq(%w[approved reserved])
  end

  it "renews a fifteen-second-old reservation and accepts a single sanitized delivery" do
    authorize_check
    request_check("claim", fields)
    assignment.events.where(kind: "reserved").update_all(created_at: Agents::Leases::Clock.current - 15.seconds)
    expect(request_check("renew", fields).fetch("renewals")).to eq(1)
    expect(request_check("renew", fields).fetch("renewals")).to eq(1)
    proof = request_check("deliver", fields.merge(outcome: "passed"))
    expect(proof.keys).to match_array(%w[assignment_id version attempt_id check renewals outcome started_at finished_at])
    expect(proof).to include("outcome" => "passed", "renewals" => 1, "attempt_id" => attempt)
    expect(request_check("deliver", fields.merge(outcome: "passed"))).to eq(proof)
    request_check("deliver", fields.merge(outcome: "failed"), status: :conflict)
    request_check("deliver", fields.merge(attempt_id: SecureRandom.uuid, outcome: "passed"), status: :conflict)
    request_check("claim", fields, status: :conflict)
    expect(ticket.reload.execution_claim_id).to be_nil
    expect(ticket.execution_destination).to eq("puckies")
    expect(Coworkers::Limits.reservations(organization)).to eq(0)
    expect(assignment.events.pluck(:kind)).to eq(%w[approved reserved delivered])
    expect(Coworkers::Assignments::Presentation.new.detail(assignment.reload)[:proof]).to eq(proof)
  end

  it "never dispatches a generic authorization or turns it into a check" do
    authorize_check(check: nil)
    expect(request_check("events").fetch("events")).to be_empty
    request_check("claim", fields, status: :conflict)
    expect(ticket.reload.execution_claim_id).to be_nil
  end

  it "advances past a cancelled page boundary and returns every waiting reference once" do
    allow_n_plus_one do
      11.times do
        item = create(:ticket, :agent_workable, organization:, project:, with_agent_workflow: true)
        receipt = Coworkers::Assignments::Prepare.call(organization:, account:, run_id: run.id, ticket_id: item.id, check: "bundle_v1").value
        expect(Coworkers::Assignments::Approve.call(organization:, account:, receipt:)).to be_ok
      end
    end
    page = request_check("events")
    expect(page.fetch("events").length).to eq(10)
    cursor = page.fetch("cursor")
    expect(Coworkers::Assignments::Cancel.call(organization:, account:, puck:, id: cursor)).to be_ok
    last = request_check("events", { cursor: })
    expect(last.fetch("cursor")).to be_nil
    expect((page["events"] + last["events"]).map { |item| item["assignment_id"] }).to eq(Coworkers::Assignment.order(:id).ids)
  end

  it "does not reserve a job which cannot complete before its mandate expires" do
    authorize_check
    assignment.update!(expires_at: Agents::Leases::Clock.current + 16.seconds)
    request_check("claim", fields, status: :conflict)
    expect(assignment.reload.status).to eq("waiting")
    expect(ticket.reload.execution_claim_id).to be_nil
  end

  it "cannot reserve the restricted check from a generic caller or reclaim it after expiry" do
    receipt = authorize_check
    expect(Coworkers::Assignments::Claim.call(organization:, account:, ticket_id: ticket.id, proposal_id: receipt["proposal_id"],
                                              version: 1, attempt_id: attempt)).to be_err
    request_check("claim", fields)
    ticket.reload.update!(execution_claim_until: Agents::Leases::Clock.current - 1.second)
    request_check("renew", fields, status: :conflict)
    request_check("deliver", fields.merge(outcome: "passed"), status: :conflict)
    expect(assignment.reload.status).to eq("reserved")
    expect(ticket.reload.execution_claim_id).to eq(attempt)
  end

  it "stops at the five-minute ceiling, even if the lease looks current" do
    authorize_check
    request_check("claim", fields)
    assignment.events.where(kind: "reserved").update_all(created_at: Agents::Leases::Clock.current - 5.minutes)
    request_check("renew", fields, status: :conflict)
    request_check("deliver", fields.merge(outcome: "failed"), status: :conflict)
    expect(assignment.reload.status).to eq("reserved")
  end

  it "does not show a stopped run in the event stream" do
    authorize_check
    run.update!(stop_requested: true)
    expect(request_check("events").fetch("events")).to be_empty
    request_check("claim", fields, status: :conflict)
  end

  it "refuses credential, version, scope and outcome changes before writing" do
    authorize_check
    request_check("events", token: SecureRandom.hex(32), status: :not_found)
    request_check("claim", fields.merge(version: 2), status: :conflict)
    request_check("claim", fields.merge(version: 1.0), status: :conflict)
    request_check("claim", fields.merge(proof: "private"), status: :conflict)
    request_check("deliver", fields.merge(outcome: "private"), status: :conflict)
    ticket.update!(description: "Different objective")
    request_check("claim", fields, status: :conflict)
    expect(ticket.reload.execution_claim_id).to be_nil
  end

  it "retains exclusivity after revocation, even for the same owner on another device" do
    authorize_check
    request_check("claim", fields)
    pairing.disconnect(device.id)
    request_check("renew", fields, status: :not_found)
    token = SecureRandom.hex(32)
    other = Coworkers::MacPairing.new(account:, organization:, token:).pair(confirmed: true).value.device
    request_check("claim", fields, mac: other, token:, status: :conflict)
    request_check("deliver", fields.merge(outcome: "failed"), mac: other, token:, status: :conflict)
    expect(ticket.reload.execution_claim_id).to eq(attempt)
  end
end
