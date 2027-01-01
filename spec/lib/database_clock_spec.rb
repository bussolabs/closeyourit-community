# frozen_string_literal: true

require "rails_helper"

RSpec.describe DatabaseClock do
  it "reads the PostgreSQL clock and ignores the clock of the Rails node" do
    real_now = Time.current

    travel_to(real_now + 10.years) do
      expect(described_class.current).to be_within(5.seconds).of(real_now)
    end
  end

  # clock_timestamp() and not now(): a claim that waited for a lock must see the time after the wait.
  it "moves on inside one transaction" do
    ApplicationRecord.transaction do
      first = described_class.current

      expect(described_class.current).to be > first
    end
  end
end
