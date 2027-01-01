# frozen_string_literal: true

require "rails_helper"

RSpec.describe Ticketing::Leases::Renew do
  let(:ticket) { create(:ticket) }
  let(:account) { create(:membership, organization: ticket.project.organization).account }
  let(:now) { Time.zone.parse("2026-08-06 09:00:00") }

  before { allow(DatabaseClock).to receive(:current).and_return(now) }

  def renew(**arguments)
    described_class.call(ticket:, account:, run_id: "run-1", ttl_seconds: 3600, **arguments)
  end

  def refusal(result) = [ result.error.code, result.error.status ]

  it "moves the end of my lease, counted from now" do
    lease = create(:ticket_lease, ticket:, account:, run_id: "run-1", expires_at: now + 1.minute)

    expect(renew.value).to eq(lease)
    expect(lease.reload.expires_at).to eq(now + 1.hour)
  end

  it "answers not found with no lease, or with an expired one" do
    expect(refusal(renew)).to eq([ "R404-LEASE-002", :not_found ])

    create(:ticket_lease, ticket:, account:, run_id: "run-1", expires_at: now)

    expect(refusal(renew)).to eq([ "R404-LEASE-002", :not_found ])
  end

  it "leaves alone the lease of someone else" do
    lease = create(:ticket_lease, ticket:, expires_at: now + 1.minute)

    expect(refusal(renew)).to eq([ "R409-LEASE-001", :conflict ])
    expect(lease.reload.expires_at).to eq(now + 1.minute)
  end

  it "stops at the end of the lease once the ticket is given to the Puckies" do
    lease = create(:ticket_lease, ticket:, account:, run_id: "run-1", expires_at: now + 1.minute)
    ticket.update!(execution_destination: "puckies", execution_version: 1, execution_proposal_id: SecureRandom.uuid)

    expect(refusal(renew)).to eq([ "R409-QUEUE-008", :conflict ])
    expect(lease.reload.expires_at).to eq(now + 1.minute)
  end

  it "refuses a time outside the limits" do
    expect(refusal(renew(ttl_seconds: 0))).to eq([ "R422-LEASE-001", :unprocessable_content ])
  end
end
