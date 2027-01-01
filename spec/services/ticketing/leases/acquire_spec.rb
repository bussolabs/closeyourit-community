# frozen_string_literal: true

require "rails_helper"

RSpec.describe Ticketing::Leases::Acquire do
  let(:organization) { create(:organization) }
  let(:ticket) { create(:ticket, organization:) }
  let(:account) { member }
  let(:now) { Time.zone.parse("2026-08-06 09:00:00") }

  before { allow(DatabaseClock).to receive(:current).and_return(now) }

  def member(*traits) = create(:account, *traits).tap { create(:membership, organization:, account: it) }

  def acquire(**arguments)
    described_class.call(ticket:, account:, run_id: "run-1", ttl_seconds: 3600, **arguments)
  end

  def refusal(result) = [ result.error.code, result.error.status ]

  it "takes a ticket nobody holds, for the time asked" do
    outcome = acquire.value

    expect(outcome.fresh).to be(true)
    expect(outcome.lease).to have_attributes(ticket:, account:, run_id: "run-1", expires_at: now + 1.hour)
  end

  it "answers the same lease to the run that already holds it, without moving its end" do
    acquire
    outcome = acquire(ttl_seconds: 7200).value

    expect(outcome.fresh).to be(false)
    expect(outcome.lease.expires_at).to eq(now + 1.hour)
  end

  it "refuses another person, and says who holds the ticket and until when" do
    acquire
    result = acquire(account: member, run_id: "run-2")

    expect(refusal(result)).to eq([ "R409-LEASE-001", :conflict ])
    expect(result.error.details).to eq(
      holder: { ticket: ticket.code, host_id: nil, account_id: account.id,
                held_by: { kind: :account, id: account.id, name: account.name },
                run_id: "run-1", agent: nil, execution_phase: nil, expires_at: now + 1.hour }
    )
  end

  it "refuses another run of the same person" do
    acquire

    expect(refusal(acquire(run_id: "run-2"))).to eq([ "R409-LEASE-001", :conflict ])
  end

  it "takes over an expired lease, on the same row" do
    expired = create(:ticket_lease, ticket:, expires_at: now)
    outcome = acquire.value

    expect(outcome.fresh).to be(true)
    expect(outcome.lease).to have_attributes(id: expired.id, account:, run_id: "run-1", expires_at: now + 1.hour)
  end

  it "lets a run take the ticket again once its time is over" do
    create(:ticket_lease, ticket:, account:, run_id: "run-1", expires_at: now - 1.second)

    expect(acquire.value.fresh).to be(true)
  end

  it "refuses a ticket given to the Puckies" do
    ticket.update!(execution_destination: "puckies", execution_version: 1, execution_proposal_id: SecureRandom.uuid)

    expect(refusal(acquire)).to eq([ "R409-QUEUE-008", :conflict ])
    expect(Ticketing::Lease.count).to eq(0)
  end

  it "keeps a manual ticket for people" do
    ticket.update!(execution_destination: "manual", execution_version: 1, execution_proposal_id: SecureRandom.uuid)

    expect(refusal(acquire(account: member(:service)))).to eq([ "R409-QUEUE-008", :conflict ])
    expect(acquire).to be_ok
  end

  it "refuses an account outside the ticket's organization" do
    expect(refusal(acquire(account: create(:account)))).to eq([ "R403-LEASE-002", :forbidden ])
  end

  it "accepts from one second to thirty days, and refuses any other time" do
    [ 0, 30.days.to_i + 1, "soon", nil ].each do |ttl_seconds|
      result = acquire(ttl_seconds:)

      expect(refusal(result)).to eq([ "R422-LEASE-001", :unprocessable_content ])
      expect(result.error.details.keys).to eq([ :ttl_seconds ])
    end
    expect(acquire(ttl_seconds: 30.days.to_i).value.lease.expires_at).to eq(now + 30.days)
  end

  it "refuses a run that is missing, too long or not a text" do
    [ nil, "", "r" * 256, 7 ].each do |run_id|
      expect(acquire(run_id:).error.details.keys).to eq([ :run_id ])
    end
  end

  it "answers not found when the ticket has just been deleted" do
    stale = Ticketing::Ticket.find(ticket.id)
    ticket.destroy!

    expect(refusal(acquire(ticket: stale))).to eq([ "R404-LEASE-001", :not_found ])
  end
end
