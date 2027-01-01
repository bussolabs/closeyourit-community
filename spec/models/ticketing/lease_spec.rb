# frozen_string_literal: true

require "rails_helper"

RSpec.describe Ticketing::Lease, type: :model do
  it "needs the run that holds the ticket and the moment it ends" do
    lease = described_class.new(ticket: create(:ticket), account: create(:account))

    expect(lease).not_to be_valid
    expect(lease.errors.attribute_names).to contain_exactly(:run_id, :expires_at)
  end

  it "goes away with its ticket and with the account that holds it" do
    of_ticket = create(:ticket_lease)
    of_account = create(:ticket_lease)

    of_ticket.ticket.destroy!
    of_account.account.destroy!

    expect(described_class.count).to eq(0)
  end

  describe "Ticket#active_lease" do
    let(:ticket) { create(:ticket) }

    it "is the lease still running by the database's clock" do
      lease = create(:ticket_lease, ticket:, expires_at: 1.minute.from_now)

      expect(ticket.active_lease).to eq(lease)
    end

    it "is nil once expired, and on a ticket nobody took" do
      expect(ticket.active_lease).to be_nil

      create(:ticket_lease, ticket:, expires_at: 1.second.ago)

      expect(ticket.reload.active_lease).to be_nil
    end

    it "compares with the moment given by a list, which cannot ask the database for every row" do
      lease = create(:ticket_lease, ticket:, expires_at: 1.hour.from_now)
      expect(DatabaseClock).not_to receive(:current)

      expect(ticket.active_lease(at: Time.current)).to eq(lease)
      expect(ticket.active_lease(at: 2.hours.from_now)).to be_nil
    end
  end
end
