# frozen_string_literal: true

require "rails_helper"

RSpec.describe Ticketing::Leases::Release do
  let(:ticket) { create(:ticket) }
  let(:account) { create(:membership, organization: ticket.project.organization).account }

  def release(**arguments) = described_class.call(ticket:, account:, run_id: "run-1", **arguments)

  def refusal(result) = [ result.error.code, result.error.status ]

  it "frees the ticket, even one given to the Puckies in the meantime" do
    create(:ticket_lease, ticket:, account:, run_id: "run-1")
    ticket.update!(execution_destination: "puckies", execution_version: 1, execution_proposal_id: SecureRandom.uuid)

    expect(release).to be_ok
    expect(Ticketing::Lease.count).to eq(0)
  end

  it "answers not found with no lease, or with an expired one" do
    expect(refusal(release)).to eq([ "R404-LEASE-002", :not_found ])

    create(:ticket_lease, ticket:, account:, run_id: "run-1", expires_at: 1.second.ago)

    expect(refusal(release)).to eq([ "R404-LEASE-002", :not_found ])
  end

  it "leaves alone the lease of someone else, and of another run of mine" do
    lease = create(:ticket_lease, ticket:)
    expect(refusal(release)).to eq([ "R409-LEASE-001", :conflict ])

    lease.update!(account:, run_id: "run-2")
    expect(refusal(release)).to eq([ "R409-LEASE-001", :conflict ])
    expect(Ticketing::Lease.count).to eq(1)
  end
end
