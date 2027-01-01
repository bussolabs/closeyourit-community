# frozen_string_literal: true

require "rails_helper"
require "timeout"

RSpec.describe Ticketing::Leases::Acquire, "PostgreSQL contention" do
  self.use_transactional_tests = false

  let(:ticket) { create(:ticket) }
  let(:accounts) { Array.new(2) { create(:membership, organization: ticket.project.organization).account } }

  after do
    organization = ticket.project.organization
    people = accounts + [ ticket.reporter, ticket.reviewer ].compact
    ticket.destroy!
    organization.reload.destroy!
    people.uniq.each { it.reload.destroy! }
  end

  it "gives a free ticket to one of two people asking together" do
    start = Queue.new
    threads = accounts.map.with_index do |account, index|
      ticket_seen = Ticketing::Ticket.find(ticket.id)
      Thread.new do
        ApplicationRecord.connection_pool.with_connection do
          start.pop
          described_class.call(ticket: ticket_seen, account:, run_id: "run-#{index}", ttl_seconds: 60)
        end
      end
    end
    2.times { start << true }
    results = Timeout.timeout(20) { threads.map(&:value) }

    winner = results.select(&:ok?).sole.value.lease
    expect(Ticketing::Lease.where(ticket:).sole).to eq(winner)
    expect(results.reject(&:ok?).sole.error.code).to eq("R409-LEASE-001")
  end
end
