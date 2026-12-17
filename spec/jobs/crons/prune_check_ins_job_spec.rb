# frozen_string_literal: true

require "rails_helper"

# CYRA-1234 — check-ins older than the retention go every night, but each monitor keeps at least
# the window Crons::IncidentHistory reads, so its recent history stays visible.
RSpec.describe Crons::PruneCheckInsJob do
  let(:retention) { described_class::RETENTION }

  around { |example| freeze_time { example.run } }

  def check_in(monitor, at)
    Crons::CheckIn.create!(monitor: monitor, checked_in_at: at, status: :ok)
  end

  it "removes check-ins older than the retention and keeps the recent ones" do
    stub_const("Crons::IncidentHistory::WINDOW", 2)
    monitor = create(:cron_monitor)
    recent = [ check_in(monitor, 1.hour.ago), check_in(monitor, 2.hours.ago), check_in(monitor, 3.hours.ago) ]
    inside = check_in(monitor, retention.ago + 1.minute)
    old = check_in(monitor, (retention + 1.day).ago)

    described_class.perform_now

    expect(monitor.check_ins.reload).to contain_exactly(*recent, inside)
    expect(Crons::CheckIn.exists?(old.id)).to be(false)
  end

  it "keeps the latest window of a quiet monitor even when it is older than the retention" do
    stub_const("Crons::IncidentHistory::WINDOW", 2)
    monitor = create(:cron_monitor)
    newest = check_in(monitor, (retention + 1.day).ago)
    second = check_in(monitor, (retention + 2.days).ago)
    oldest = check_in(monitor, (retention + 3.days).ago)

    described_class.perform_now

    expect(monitor.check_ins.reload).to contain_exactly(newest, second)
    expect(Crons::CheckIn.exists?(oldest.id)).to be(false)
  end

  it "does not touch a monitor with fewer check-ins than the window" do
    monitor = create(:cron_monitor)
    old = check_in(monitor, (retention + 30.days).ago)

    described_class.perform_now

    expect(Crons::CheckIn.exists?(old.id)).to be(true)
  end

  it "runs every night on the batch lane" do
    recurring = YAML.load_file(Rails.root.join("config/recurring.yml"), aliases: true)
    entry = recurring.fetch("production")["prune_cron_check_ins"]

    expect(entry).to include("class" => described_class.name, "queue" => "batch")
  end
end
