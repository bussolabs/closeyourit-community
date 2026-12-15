# frozen_string_literal: true

require "rails_helper"

RSpec.describe Servers::Ingest::Scrub do
  it "preserves the agent schema and innocuous values through repeated cleaning" do
    raw = { "host" => { "hostname" => "worker-1" }, "data" => { "stats" => { "cpu" => 12 } },
            "journal" => { "entries" => [ { "c" => "cursor", "m" => "getty@tty1.service stopped" } ] } }
    expect(described_class.call(payload: raw)).to eq(raw)
  end

  it "scrubs every shared text example recursively without changing field names" do
    cases = JSON.parse(Rails.root.join("spec/fixtures/ingest/secret_scrubbing_cases.json").read).fetch("cases")
    cases.each do |sample|
      input = sample.fetch("input").join
      raw = { "journal" => { "nested" => [ input, { "m" => input } ],
                             "entries" => [ { "c" => "cursor", "m" => input } ] } }
      cleaned = described_class.call(payload: raw)
      normalized = Servers::Ingest::Normalize.call(payload: cleaned)
      expect(normalized.journal_entries.first[:message]).to eq(sample.fetch("expected"))
      expect(cleaned.dig("journal", "nested", 0)).to eq(cleaned.dig("journal", "nested", 1, "m"))
      expect(described_class.call(payload: cleaned)).to eq(cleaned)
      expect(raw.dig("journal", "nested", 0)).to eq(input)
    end
  end
end
