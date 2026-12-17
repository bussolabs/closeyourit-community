# frozen_string_literal: true

require "rails_helper"

RSpec.describe Ingest::DailyVolume do
  let(:project) { create(:project) }
  let(:cache) { ActiveSupport::Cache::MemoryStore.new }
  let(:noon) { Time.utc(2026, 12, 16, 12) }

  before { allow(Rails).to receive(:cache).and_return(cache) }

  describe ".limit_bytes" do
    it "uses a generous default when the project sets none" do
      expect(described_class.limit_bytes(project)).to eq(described_class::DEFAULT_LIMIT_MB.megabytes)
    end

    it "uses the project's own limit when set" do
      project.update!(daily_ingest_limit_mb: 3)
      expect(described_class.limit_bytes(project)).to eq(3.megabytes)
    end
  end

  describe ".admit?" do
    before { project.update!(daily_ingest_limit_mb: 1) }

    it "admits data while the day's total stays within the limit" do
      expect(described_class.admit?(project:, bytes: 600.kilobytes, at: noon)).to be(true)
      expect(described_class.admit?(project:, bytes: 424.kilobytes, at: noon)).to be(true)
    end

    it "refuses data once the day's total goes over the limit" do
      described_class.admit?(project:, bytes: 1.megabyte, at: noon)
      expect(described_class.admit?(project:, bytes: 1, at: noon)).to be(false)
    end

    it "starts again from zero on the next day" do
      described_class.admit?(project:, bytes: 2.megabytes, at: noon)
      expect(described_class.admit?(project:, bytes: 1, at: noon + 1.day)).to be(true)
    end

    it "counts each project on its own" do
      other = create(:project)
      described_class.admit?(project:, bytes: 2.megabytes, at: noon)
      expect(described_class.admit?(project: other, bytes: 1, at: noon)).to be(true)
    end

    it "lets data through when the cache cannot count" do
      allow(cache).to receive(:increment).and_return(nil)
      expect(described_class.admit?(project:, bytes: 5.megabytes, at: noon)).to be(true)
    end
  end

  describe ".first_refusal?" do
    it "is true once per project and day" do
      expect(described_class.first_refusal?(project:, at: noon)).to be(true)
      expect(described_class.first_refusal?(project:, at: noon)).to be(false)
      expect(described_class.first_refusal?(project:, at: noon + 1.day)).to be(true)
    end
  end

  describe ".seconds_until_reset" do
    it "counts the seconds to the next UTC midnight" do
      expect(described_class.seconds_until_reset(noon)).to eq(12.hours.to_i)
    end
  end
end
