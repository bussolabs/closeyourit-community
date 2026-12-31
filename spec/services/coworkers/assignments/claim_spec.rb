# frozen_string_literal: true

require "rails_helper"

RSpec.describe "Exclusive Puckies assignment" do
  include SystemWaitHelpers

  let(:organization) { create(:organization) }
  let(:account) { create(:account).tap { |a| create(:membership, organization:, account: a, role: :owner) } }
  let(:project) { create(:project, organization:) }
  let!(:ticket) { create(:ticket, :agent_workable, organization:, project:, with_agent_workflow: true) }
  let(:puck) { Coworkers::Puck.create!(organization:, account:, name: "Review", instructions: "Inspect") }
  let!(:run) do
    puck.runs.create!(kind: "chat", status: "completed", input: "Check", account:,
                      scope: Coworkers::Scope.capture(account:, organization:, puck:))
  end
  let(:proposal) { build_route }
  let(:attempt) { SecureRandom.uuid }

  def build_route(destination = "puckies", version: 0, **extra)
    payload = { ticket_id: ticket.id, project_id: project.id, destination:, execution_version: version,
                expires_at: 1.hour.from_now.iso8601, **extra }
    run.action_proposals.create!(organization:, account:, kind: :start_agent_work, payload:)
  end

  def confirm(record = proposal)
    Assistant::Proposals::Confirm.call(proposal: record, account:, organization:)
  end

  def take(**options)
    Coworkers::Assignments::Claim.call(organization:, account:, ticket_id: ticket.id,
                                      proposal_id: proposal.id, version: 1, attempt_id: attempt, **options)
  end

  def queue = Agents::TicketQueues::Candidates.new(project:, host: nil)

  describe "a durable assignment" do
    def assignment = Coworkers::Assignment.find_by!(proposal_id: proposal.id)

    def cancel(actor: account)
      Coworkers::Assignments::Cancel.call(organization:, account: actor, puck:, id: assignment.id)
    end

    it "keeps one waiting assignment overnight without dispatch, budget or a new run" do
      proposal.update!(payload: proposal.payload.merge("expires_at" => 2.days.from_now.iso8601))
      expect(confirm).to be_ok
      expect(confirm).to be_ok
      expect(ticket.reload.execution_version).to eq(1)
      expect(Coworkers::Assignment.where(ticket_id: ticket.id).count).to eq(1)
      expect(assignment).to have_attributes(status: "waiting", version: 1, account_id: account.id, puck_id: puck.id,
                                            project_id: project.id, run_id: run.id, objective: ticket.title,
                                            token_limit: Coworkers::Limits.tokens("task"))
      travel 12.hours do
        Coworkers::Limits.reap(puck.runs)
        expect(assignment.events.pluck(:position, :kind, :reason, :attempt_id)).to eq([ [ 1, "approved", "mac_unavailable", nil ] ])
        expect(Coworkers::Limits.reservations(organization)).to eq(0)
        expect(Coworkers::Limits.available?(organization, "task")).to be(true)
        expect(puck.runs.count).to eq(1)
        expect(queue.head_id).to be_nil
        expect(cancel).to be_ok
        expect(cancel).to be_ok
      end
      expect(take).to be_err
      expect(confirm).to be_err
      expect(assignment.status).to eq("cancelled")
      expect(assignment.events.pluck(:kind)).to eq(%w[approved cancelled])
      expect(ticket.reload.execution_claim_id).to be_nil
      expect(queue.head_id).to be_nil
    end

    it "rolls back approval, assignment and history together in the caller's transaction" do
      original = proposal
      ApplicationRecord.transaction(requires_new: true) do
        expect(confirm(original)).to be_ok
        expect(assignment.events.pluck(:kind)).to eq([ "approved" ])
        raise ActiveRecord::Rollback
      end
      expect(original.reload).to be_status_pending
      expect(ticket.reload).to have_attributes(execution_destination: "legacy", execution_version: 0)
      expect(Coworkers::Assignment.where(ticket_id: ticket.id)).to be_empty
    end

    it "keeps a removed decision from authorizing admission without erasing its history" do
      expect(confirm).to be_ok
      id = assignment.id
      proposal.destroy!
      expect(take).to be_err
      expect(Coworkers::Assignment.find(id).events.pluck(:kind)).to eq([ "approved" ])
      expect(cancel).to be_ok
    end

    it "never replays a withdrawn decision or an old deadline, even if its payload changes" do
      deadline = Agents::Leases::Clock.current + 1.second
      proposal.update!(payload: proposal.payload.merge("expires_at" => deadline.iso8601(6)))
      expect(confirm).to be_ok
      wait_until("PostgreSQL deadline", timeout: 5) { Agents::Leases::Clock.current >= deadline }
      proposal.reload.update!(payload: proposal.payload.merge("expires_at" => 1.day.from_now.iso8601))
      expect(confirm).to be_err
      expect(take).to be_err
      expect(assignment.status).to eq("waiting")
      expect(cancel).to be_ok
    end

    it "retains a reservation event only when its receipt is still valid at commit" do
      expect(confirm).to be_ok
      expect(take).to be_ok
      ticket.reload.update!(execution_claim_until: 1.second.ago)
      expect(take).to be_err
      expect(assignment.events.pluck(:kind)).to eq(%w[approved reserved])
    end

    it "does not dispatch or charge an assignment while the task lane is occupied" do
      expect(confirm).to be_ok
      lane = puck.runs.create!(kind: "task", status: "running", account:, input: "Another task")
      expect(take).to be_err
      expect(assignment.events.pluck(:kind)).to eq([ "approved" ])
      expect(Coworkers::Limits.reservations(organization)).to eq(0)
      lane.update!(status: "completed")
      expect(take).to be_ok
    end

    it "renders a safe reason if the conversation disappears while presenting a result" do
      expect(confirm).to be_ok
      current = assignment
      run.destroy!
      expect(Coworkers::Assignments::Presentation.new.summary(current.reload).fetch("reason")).to eq("grant_unavailable")
      expect(current.events.pluck(:kind)).to eq([ "approved" ])
    end

    it "distinguishes a reservation from the mandate, the run and its redelivery" do
      expect(confirm).to be_ok
      2.times { expect(take).to be_ok }
      expect(cancel).to be_err
      expect(assignment.status).to eq("reserved")
      expect(assignment.events.pluck(:position, :kind, :attempt_id)).to eq([ [ 1, "approved", nil ], [ 2, "reserved", attempt ] ])
      expect(puck.runs.count).to eq(1)
    end

    it "keeps superseded work separate and refuses a stale confirmation or cancellation" do
      expect(confirm).to be_ok
      newer = build_route("puckies", version: 1)
      expect(confirm(newer)).to be_ok
      expect(confirm).to be_err
      expect(cancel).to be_err
      expect(take).to be_err
      expect(assignment.events.pluck(:kind)).to eq(%w[approved superseded])
      expect(take(proposal_id: newer.id, version: 2)).to be_ok
      expect(Coworkers::Assignment.where(ticket_id: ticket.id).count).to eq(2)
    end

    it "preserves a cancelled record when the ticket is removed" do
      expect(confirm).to be_ok
      ticket.destroy!
      expect(assignment.status).to eq("cancelled")
      expect(assignment.events.last.reason).to eq("ticket_removed")
      expect(take).to be_err
    end

    it "refuses a second approval or cancellation after a scope change" do
      expect(confirm).to be_ok
      expect(cancel(actor: create(:account))).to be_err
      run.update!(scope: run.scope.merge("project_ids" => []))
      expect(confirm).to be_err
      expect(cancel).to be_err
      expect(assignment.events.count).to eq(1)
    end

    it "never passes a revoked assignment to the reserve path" do
      expect(confirm).to be_ok
      run.update!(stop_requested: true)
      expect(confirm).to be_err
      expect(take).to be_err
      expect(cancel).to be_ok
      expect(assignment.status).to eq("cancelled")
    end
  end

  it "reserves one checked assignment without starting a legacy worker" do
    expect(queue.head_id).to eq(ticket.id)
    expect { expect(confirm).to be_ok }.not_to change(Coworkers::Run, :count)
    expect(ticket.reload).to have_attributes(execution_destination: "puckies", execution_version: 1,
                                             execution_proposal_id: proposal.id)
    expect(queue.head_id).to be_nil
    expect(queue.hold_reason(ticket.id)).to eq(:assigned_elsewhere)
    expect(queue.held_ids([ ticket.id ])).to eq(ticket.id => :assigned_elsewhere)
    expect(queue.snapshot(ticket.id)).to be_nil
    expect(take).to be_ok
    expect(take).to be_ok
    expect(take(attempt_id: SecureRandom.uuid)).to be_err
    expect(ticket.reload.execution_claim_id).to eq(attempt)
    expect(ticket.execution_claim_until).to be <= 45.seconds.from_now
    expect(ticket.agent_lease).to be_nil
    expect(ticket.agent_workflow.attempts).to be_empty
    expect(confirm(build_route("automator", version: 1))).to be_err
  end

  it "checks the version, identity and organization before granting a claim" do
    expect(confirm).to be_ok
    expect(take(account: create(:account))).to be_err
    expect(take(organization: create(:organization))).to be_err
    expect(take(proposal_id: SecureRandom.uuid)).to be_err
    expect(take(version: 0)).to be_err
    expect(take(attempt_id: "")).to be_err
    expect(ticket.reload.execution_claim_id).to be_nil
  end

  it "refuses stale, expired, unknown and cross-project instructions without enabling automation" do
    expect(confirm(build_route(version: 1))).to be_err
    expect(confirm(build_route(expires_at: 1.minute.ago.iso8601))).to be_err
    expect(confirm(build_route("other"))).to be_err
    expect(confirm(build_route(project_id: SecureRandom.uuid))).to be_err
    ticket.update!(agent_eligibility: :blocked)
    expect(confirm).to be_err
    expect(ticket.reload).to be_agent_eligibility_blocked
    expect(ticket.execution_version).to eq(0)
  end

  it "rechecks questions, pause and withdrawal even on replay" do
    expect(confirm).to be_ok
    question = Ticketing::Question.create!(ticket:, author: account, body: "Which folder?", blocking: true)
    expect(take).to be_err
    question.update!(closed_at: Time.current)
    project.update!(paused: true)
    expect(take).to be_err
    project.update!(paused: false)
    expect(take).to be_ok
    ticket.update!(agent_eligibility: :blocked)
    expect(take).to be_err
  end

  it "rejects a stopped Puck or a narrowed scope even when the owner can still see the project" do
    expect(confirm).to be_ok
    run.update!(stop_requested: true)
    expect(take).to be_err
    run.update!(stop_requested: false, scope: run.scope.merge("project_ids" => []))
    expect(take).to be_err
  end

  it "never reuses an expired reservation or allows an implicit handover" do
    expect(confirm).to be_ok
    expect(take).to be_ok
    ticket.reload.update!(execution_claim_until: 1.second.ago)
    expect(take).to be_err
    expect(take(attempt_id: SecureRandom.uuid)).to be_err
    expect(confirm(build_route("manual", version: 1))).to be_err
    expect(ticket.reload.execution_claim_id).to eq(attempt)
  end

  it "does not grant a claim with insufficient monthly capacity" do
    expect(confirm).to be_ok
    budget = Coworkers::Budget.create!(organization:, monthly_token_cap: Coworkers::Limits.tokens("task") - 1)
    expect(take).to be_err
    budget.update!(monthly_token_cap: Coworkers::Limits.tokens("task"))
    expect(take).to be_ok
    expect(Coworkers::Budget.allows?(organization, 1)).to be(false)
    expect(take).to be_ok
  end

  it "allows a fresh host selection only after confirmation for Automator" do
    create(:github_repository, project:)
    service_account = Accounts::Service::Create.call(organization:, name: "Host SA", project_ids: [ project.id ]).value
    host = create(:agent_host, organization:, service_account:, last_heartbeat_at: Time.current,
                               repositories: [ project.key ], runtimes: [ { "name" => "claude", "present" => true } ])
    expect(confirm(build_route("automator"))).to be_ok
    token = Agents::TicketQueues::Selection.issue(ticket: ticket.reload, host:)
    result = Agents::TicketQueues::Claim.call(organization:, host:, selection_token: token,
      params: { host_id: host.id, run_id: "fresh", ttl_seconds: Agents::PhaseProfile.fetch("triage").ttl })
    expect(result).to be_ok
    expect(ticket.reload.agent_lease.host_id).to eq(host.id)
    expect(confirm(build_route(version: 1))).to be_err
  end

  it "reserves manual work for a human even when a service account belongs to the project" do
    service = Accounts::Service::Create.call(organization:, name: "Host SA", project_ids: [ project.id ]).value
    expect(confirm(build_route("manual"))).to be_ok
    acquire = lambda do |actor|
      Agents::Leases::Acquire.call(organization:, ticket_reference: ticket.code, holder: Agents::Leases::Holder.account(actor),
                                   params: { ticket: ticket.code, run_id: SecureRandom.uuid, ttl_seconds: 45 })
    end
    expect(acquire.call(service)).to be_err
    expect(acquire.call(account)).to be_ok
    expect(ticket.reload.agent_lease.account_id).to eq(account.id)
  end

  it "bounds the receipt by the original deadline and keeps the slot reserved when expired" do
    deadline = 25.seconds.from_now.change(usec: 0)
    record = build_route(expires_at: deadline.iso8601)
    expect(confirm(record)).to be_ok
    expect(take(proposal_id: record.id).value.expires_at).to eq(deadline)
    ticket.reload.update!(execution_claim_until: 1.second.ago)
    expect(Coworkers::Limits.available?(organization, "task")).to be(false)
    expect(Coworkers::Limits.available?(create(:organization), "task")).to be(true)
  end

  it "rolls back a reservation if the deadline passes during the write" do
    run
    deadline = Agents::Leases::Clock.current + 2.seconds
    record = build_route(expires_at: deadline.iso8601(6))
    expect(confirm(record)).to be_ok
    observed = false
    observer = lambda do |*args|
      if args.last[:name] == "Ticketing::Ticket Update"
        observed = true
        wait_until("PostgreSQL deadline", timeout: 5) { Agents::Leases::Clock.current >= deadline }
      end
    end
    ActiveSupport::Notifications.subscribed(observer, "sql.active_record") do
      expect(take(proposal_id: record.id)).to be_err
    end
    expect(observed).to be(true)
    expect(ticket.reload.execution_claim_id).to be_nil
    expect(ticket.execution_claim_until).to be_nil
    expect(Coworkers::Limits.reservations(organization)).to eq(0)
  end

  it "retains an approved automated route after the decision expires" do
    run
    deadline = Agents::Leases::Clock.current + 1.second
    record = build_route("automator", expires_at: deadline.iso8601(6))
    expect(confirm(record)).to be_ok
    wait_until("PostgreSQL deadline", timeout: 5) { Agents::Leases::Clock.current >= deadline }
    expect(queue.head_id).to eq(ticket.id)
    expect(take(proposal_id: record.id)).to be_err
  end

  it "counts unresolved reservations against future monthly budgets" do
    run
    deadline = Agents::Leases::Clock.current + 1.second
    record = build_route(expires_at: deadline.iso8601(6))
    expect(confirm(record)).to be_ok
    expect(take(proposal_id: record.id)).to be_ok
    wait_until("PostgreSQL deadline", timeout: 5) { Agents::Leases::Clock.current >= deadline }
    expect(take(proposal_id: record.id)).to be_err
    expect(Coworkers::Budget.used_this_month(organization, at: 1.month.from_now)).to eq(Coworkers::Limits.tokens("task"))
    expect(Coworkers::Limits.available?(organization, "task")).to be(false)
  end

  it "rechecks missing staging access after approval" do
    expect(confirm).to be_ok
    project.environments << create(:environment, organization:, code: "staging", label: "Staging")
    expect(take).to be_err
    expect(ticket.reload.execution_claim_id).to be_nil
  end

  it "never accepts a proposal produced by a rule" do
    proposal.update!(origin: "rule")
    expect(confirm).to be_err
    expect(ticket.reload.execution_version).to eq(0)
  end

  it "keeps a claim despite a stale deletion request" do
    expect(confirm).to be_ok
    expect(take).to be_ok
    expect(ticket.destroy).to be(false)
    expect(ticket.reload.execution_claim_id).to eq(attempt)
  end

  it "does not approve a legacy request on a reserved ticket" do
    expect(confirm).to be_ok
    record = run.action_proposals.create!(organization:, account:, kind: :start_agent_work, payload: { ticket_id: ticket.id })
    expect(confirm(record)).to be_err
    expect(ticket.reload.execution_proposal_id).to eq(proposal.id)
  end

  it "rejects a previous proposal after a round trip and preserves exclusions" do
    expect(confirm).to be_ok
    expect(confirm(build_route("manual", version: 1))).to be_ok
    expect(take).to be_err
    expect(confirm(build_route("automator", version: 2))).to be_ok
    expect(ticket.reload.execution_version).to eq(3)
    expect(queue.head_id).to eq(ticket.id)
    expect(take).to be_err
  end
end
