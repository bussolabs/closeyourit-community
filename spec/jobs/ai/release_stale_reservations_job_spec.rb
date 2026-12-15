# frozen_string_literal: true

require "rails_helper"

# CYRA-1125 — a process killed mid-call never runs the `ensure` that releases its reservation: its
# tokens come back once its own reservation row has been silent for six minutes. A call still running
# beats its row, and a call that closes after the sweep never gives back what others reserved since.
RSpec.describe Ai::ReleaseStaleReservationsJob, type: :job do
  let(:key) { AiGateway::Keys::Issue.call(name: "Acme", monthly_token_limit: 10_000).value[:key] }
  let(:organization) { create(:organization) }
  let(:march) { Date.new(2026, 3, 1) }

  before { Settings::Global.instance.update!(ai_org_monthly_token_cap: 10_000) }

  after { Ai::Configuration.reset! }

  def at(hour, minute = 0, second = 0, &) = travel_to(Time.zone.local(2026, 3, 10, hour, minute, second), &)
  def key_reserved = key.usages.find_by(month: march).tokens_reserved
  # Ai::TokenBudget reads the current month: its checks run inside `at`, on March.

  it "frees what a dead process left reserved on a key and on an organization, keeping the real usage" do
    at(9) do
      AiGateway::RecordUsage.call(key:, tokens_input: 300, tokens_output: 0)
      AiGateway::Reservation.take(key:, tokens: 9_000)
      Ai::TokenBudget.record(organization.id, 300)
      Ai::TokenBudget.reserve!(organization.id, 9_000)
    end

    at(9, 7) do
      expect(AiGateway::Reservation.take(key:, tokens: 1_000)).to be_nil

      described_class.perform_now

      expect(key.usages.find_by(month: march)).to have_attributes(tokens_input: 300, tokens_reserved: 0)
      expect(Ai::TokenBudget.spent(organization.id)).to eq(300)
      expect(Ai::TokenBudget.reserved(organization.id)).to eq(0)
      expect(Ai::TokenReservation.count).to eq(0)
      expect(AiGateway::Reservation.take(key:, tokens: 1_000)).to be_present
    end
  end

  it "keeps the reservation of a call that may still be running" do
    at(9) do
      AiGateway::Reservation.take(key:, tokens: 500)
      Ai::TokenBudget.reserve!(organization.id, 500)
    end

    at(9, 5) do
      described_class.perform_now

      expect(key_reserved).to eq(500)
      expect(Ai::TokenBudget.reserved(organization.id)).to eq(500)
    end
  end

  it "keeps the reservation of a stream that runs past six minutes while it beats" do
    stream = at(9) { AiGateway::Reservation.take(key:, tokens: 500) }
    budget = at(9) { Ai::TokenBudget.reserve!(organization.id, 500) }
    at(9, 4) do
      stream.beat
      budget.beat
    end

    at(9, 9) do
      described_class.perform_now

      expect(key_reserved).to eq(500)
      expect(Ai::TokenBudget.reserved(organization.id)).to eq(500)
      expect(AiGateway::Reservation.take(key:, tokens: 9_501)).to be_nil
    end

    at(9, 10) do
      stream.settle(tokens_input: 40, tokens_output: 2)
      budget.settle(42)
    end
    expect(key.usages.find_by(month: march)).to have_attributes(tokens_input: 40, tokens_output: 2, tokens_reserved: 0)
    at(9, 11) { expect([ Ai::TokenBudget.spent(organization.id), Ai::TokenBudget.reserved(organization.id) ]).to eq([ 42, 0 ]) }
  end

  it "beats at most once every half minute, so a stream does not write once per chunk" do
    reservation = at(9) { AiGateway::Reservation.take(key:, tokens: 500) }
    allow(Ai::TokenReservation).to receive(:beat).and_call_original

    at(9, 0, 29) { 5.times { reservation.beat } }
    at(9, 0, 30) { 5.times { reservation.beat } }

    expect(Ai::TokenReservation).to have_received(:beat).once
  end

  it "frees a dead call's reservation on a key that other calls keep busy" do
    at(9) { AiGateway::Reservation.take(key:, tokens: 4_000) }
    alive = at(9, 2) { AiGateway::Reservation.take(key:, tokens: 500) }
    at(9, 5) { alive.beat }

    at(9, 7) { described_class.perform_now }

    expect(key_reserved).to eq(500)
    at(9, 8) { alive.release }
    expect(key_reserved).to eq(0)
  end

  # A swept call that wakes up must not give back the tokens of a call that reserved after the sweep:
  # they would be counted nowhere, and the cap would let more through.
  it "lets a call that closes after the sweep add its usage without lowering newer reservations" do
    late_key = at(9) { AiGateway::Reservation.take(key:, tokens: 500) }
    late_budget = at(9) { Ai::TokenBudget.reserve!(organization.id, 500) }
    at(9, 7) { described_class.perform_now }
    newer_key = at(9, 8) { AiGateway::Reservation.take(key:, tokens: 500) }
    at(9, 8) { Ai::TokenBudget.reserve!(organization.id, 500) }

    at(9, 9) do
      late_key.settle(tokens_input: 40, tokens_output: 2)
      late_budget.release
    end

    expect(key.usages.find_by(month: march)).to have_attributes(tokens_input: 40, tokens_output: 2, tokens_reserved: 500)
    at(9, 9) { expect(Ai::TokenBudget.reserved(organization.id)).to eq(500) }
    at(9, 10) { expect(AiGateway::Reservation.take(key:, tokens: 10_000 - 42 - 500 + 1)).to be_nil }
    at(9, 11) { newer_key.release }
    expect(key_reserved).to eq(0)
  end

  it "frees each dead reservation once, even when a call and the sweep close it together" do
    reservation = at(9) { AiGateway::Reservation.take(key:, tokens: 500) }
    at(9, 1) { AiGateway::Reservation.take(key:, tokens: 300) }

    at(9, 8) do
      [ Thread.new { described_class.perform_now }, Thread.new { reservation.release } ].each(&:join)
    end

    expect(key_reserved).to eq(0)
    expect(Ai::TokenReservation.count).to eq(0)
  end
end
