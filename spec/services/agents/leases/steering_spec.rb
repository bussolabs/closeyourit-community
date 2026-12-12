# frozen_string_literal: true

require "rails_helper"

# CYRA-1134 — a person pauses, resumes or stops the work a machine holds on a ticket; the machine reads the
# order in the answer to its renewal.
RSpec.describe "Pausing and stopping a machine's work" do
  let(:organization) { create(:organization) }
  let(:project) { create(:project, organization:, key: "CYAU") }
  let(:ticket) { create(:ticket, organization:, project:, with_agent_workflow: true) }
  let(:workflow) { ticket.agent_workflow }
  let(:host) { create(:agent_host, organization:, hostname: "minion-1.local") }
  let(:person) { create(:account, name: "Ada Rossi") }
  let(:params) { { ticket: ticket.code, host_id: host.id, run_id: "run-42", ttl_seconds: 600 } }
  let!(:lease) do
    create(:agent_lease, organization:, ticket:, host:, run_id: "run-42", agent: "triage", expires_at: 1.hour.from_now)
  end
  let!(:attempt) do
    create(:agent_attempt, organization:, workflow:, host:, phase: "triage", external_run_id: "run-42")
  end

  before do
    account = host.service_account || create(:account, :service)
    create(:membership, account:, organization:) unless account.memberships.exists?(organization_id: organization.id)
    host.update!(service_account: account)
    create(:project_membership, account:, project:)
    create(:membership, :owner, organization:, account: person)
    create(:project_membership, project:, account: person)
    workflow.update!(triage_started_at: 5.minutes.ago)
  end

  def renew
    Agents::Leases::Renew.call(organization:, holder: Agents::Leases::Holder.host(host),
                               ticket_reference: ticket.code, params:)
  end

  def events(action) = Ticketing::Event.where(ticket:, action:)

  describe "pause and resume" do
    it "tells the machine to suspend, then to continue, and keeps the ticket with it" do
      expect(Agents::Leases::RequestPause.call(ticket:, actor: person)).to be_ok
      paused = renew
      expect(paused.value).to have_attributes(command: "pause", host:)
      expect(AgentLeaseSerializer.new(paused.value).as_json).to include("command" => "pause")

      expect(Agents::Leases::RequestResume.call(ticket:, actor: person)).to be_ok
      expect(renew.value.command).to eq("continue")
      expect(Agents::Lease.find_by(ticket:)).to have_attributes(host:, run_id: "run-42")
      expect(attempt.reload).to be_status_running
    end

    it "writes who paused and who resumed in the ticket history" do
      Agents::Leases::RequestPause.call(ticket:, actor: person)
      Agents::Leases::RequestPause.call(ticket:, actor: person)
      Agents::Leases::RequestResume.call(ticket:, actor: person)

      expect(events("agent_work_paused").sole).to have_attributes(actor: person, data: include("host" => "minion-1.local"))
      expect(events("agent_work_resumed").sole.actor).to eq(person)
    end
  end

  describe "stop" do
    it "frees the ticket at the next renewal, cancels the step and keeps the work stopped" do
      expect(Agents::Leases::RequestStop.call(ticket:, actor: person)).to be_ok

      result = renew

      expect(result).to be_ok
      expect(AgentLeaseSerializer.new(result.value).as_json).to include("command" => "stop")
      expect(Agents::Lease.find_by(ticket:)).to be_nil
      expect(Agents::Leases::Tombstone.where(ticket:, run_id: "run-42")).to exist
      expect(attempt.reload).to be_status_cancelled
      expect(workflow.reload).to have_attributes(blocked_kind: "stopped_by_person", blocked_phase: "triage",
                                                 ready_execution_phase: nil)
      expect(workflow.work_stop).to eq([ :person, "Ada Rossi" ])
      expect(renew.error.code).to eq("R404-LEASE-002")
    end

    it "leaves a machine that no longer answers only a few minutes" do
      Agents::Leases::RequestStop.call(ticket:, actor: person)

      expect(lease.reload.expires_at).to be <= Time.current + Agents::Constants::LEASE_STOP_GRACE + 5.seconds
      travel(Agents::Constants::LEASE_STOP_GRACE + 1.minute) do
        expect(lease.reload.active_at?(Time.current)).to be(false)
      end
    end

    it "records one stop in the history however many times it is pressed" do
      2.times { Agents::Leases::RequestStop.call(ticket:, actor: person) }
      expect(Agents::Leases::RequestPause.call(ticket:, actor: person)).to be_ok

      expect(events("agent_work_stopped").sole).to have_attributes(actor: person, data: include("reason" => "person"))
      expect(events("agent_work_paused")).to be_empty
    end

    it "answers even on a lease whose deadline the queue already fixed" do
      lease.update!(authoritative_ttl_seconds: 600)
      Agents::Leases::RequestStop.call(ticket:, actor: person)

      expect(renew.value.command).to eq("stop")
      expect(Agents::Lease.find_by(ticket:)).to be_nil
    end

    it "is retried from the existing button, which reopens the stopped step" do
      Agents::Leases::RequestStop.call(ticket:, actor: person)
      renew
      organization.update!(cto: person)

      expect(Agents::Workflows::Unblock.call(workflow: workflow.reload, actor: person)).to be_ok
      expect(workflow.reload).to have_attributes(blocked_at: nil, triage_started_at: nil)
    end
  end

  describe "a pause past its limit" do
    it "becomes a stop decided by the system at the next renewal" do
      Agents::Leases::RequestPause.call(ticket:, actor: person)
      lease.reload.update!(pause_requested_at: (Agents::Constants::LEASE_PAUSE_LIMIT + 1.minute).ago)

      result = renew

      expect(result.value.command).to eq("stop")
      expect(Agents::Lease.find_by(ticket:)).to be_nil
      expect(attempt.reload).to be_status_cancelled
      stop = events("agent_work_stopped").sole
      expect(stop).to have_attributes(actor: nil, actor_name: I18n.t("member.tickets.activity.system.work_steering"),
                                      data: include("reason" => "pause_limit"))
      expect(workflow.reload.work_stop).to eq([ :pause_limit, "Ada Rossi" ])
    end

    it "keeps the pause while it is within the limit" do
      Agents::Leases::RequestPause.call(ticket:, actor: person)

      expect(renew.value.command).to eq("pause")
      expect(events("agent_work_stopped")).to be_empty
    end
  end

  describe "who and what can be steered" do
    it "leaves a person's own lease alone" do
      lease.destroy!
      human = create(:agent_lease, organization:, ticket:, host: nil, agent: nil, account: person)

      expect(Agents::Leases::RequestStop.call(ticket:, actor: person).error.code).to eq("R409-LEASE-007")
      expect(human.reload).not_to be_stop_requested
    end

    it "refuses a ticket no machine holds" do
      lease.update!(expires_at: 1.minute.ago)

      expect(Agents::Leases::RequestPause.call(ticket:, actor: person)).to be_err
    end

    it "lets an old machine that ignores the order keep renewing" do
      expect(renew.value.command).to eq("continue")
      expect(renew).to be_ok
    end

    it "gives a reused lease row a clean slate" do
      Agents::Leases::RequestPause.call(ticket:, actor: person)
      lease.update_columns(expires_at: 1.minute.ago)
      other = create(:agent_host, organization:)
      account = create(:account, :service)
      create(:membership, account:, organization:)
      other.update!(service_account: account)
      create(:project_membership, account:, project:)

      result = Agents::Leases::Acquire.call(
        organization:, holder: Agents::Leases::Holder.host(other), ticket_reference: ticket.code,
        params: { ticket: ticket.code, host_id: other.id, run_id: "run-43", agent: "triage", ttl_seconds: 60 }
      )

      expect(result.value.lease).to have_attributes(host: other, command: "continue", pause_requested_by_id: nil)
    end
  end
end
