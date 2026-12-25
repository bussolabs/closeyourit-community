# frozen_string_literal: true

require "rails_helper"

# CYRA-1197 — an item the machine keeps failing to judge must not hold back the ones behind it.
RSpec.describe Agents::Supporters::OfferLimit do
  let(:host) { create(:agent_host) }

  around do |example|
    original = Rails.cache
    Rails.cache = ActiveSupport::Cache::MemoryStore.new
    example.run
  ensure
    Rails.cache = original
  end

  it "rests an item offered the maximum number of times without a verdict" do
    (described_class::MAX_OFFERS - 1).times { described_class.offered!(host, "sha256:a") }
    expect(described_class.resting?(host, "sha256:a")).to be(false)

    described_class.offered!(host, "sha256:a")

    expect(described_class.resting?(host, "sha256:a")).to be(true)
    expect(described_class.resting?(host, "sha256:b")).to be(false)
  end

  it "offers the item again once the window has passed" do
    described_class::MAX_OFFERS.times { described_class.offered!(host, "sha256:a") }

    travel_to(described_class::WINDOW.from_now + 1.minute) do
      expect(described_class.resting?(host, "sha256:a")).to be(false)
    end
  end

  # CYRA-1386 — every machine was offered the same plan at once: 712 verdicts for 170 plans on one shared quota.
  describe "one machine at a time" do
    let(:other) { create(:agent_host) }

    it "holds an item offered to one machine away from the others" do
      described_class.offered!(host, "sha256:a")

      expect(described_class.resting?(other, "sha256:a")).to be(true)
      expect(described_class.resting?(host, "sha256:a")).to be(false)
      expect(described_class.resting?(other, "sha256:b")).to be(false)
    end

    # CYRA-1456 — asked again, the machine posted no verdict: its session failed, and the healthy ones waited 30 minutes.
    it "frees the item for the others when the same machine asks for it again" do
      2.times { described_class.offered!(host, "sha256:a") }

      expect(described_class.resting?(other, "sha256:a")).to be(false)
    end

    it "lets another machine take the item once the reservation is over" do
      described_class.offered!(host, "sha256:a")

      travel_to(described_class::RESERVATION.from_now + 1.minute) do
        expect(described_class.resting?(other, "sha256:a")).to be(false)
      end
    end
  end
end
