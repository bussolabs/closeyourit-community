# frozen_string_literal: true

require "rails_helper"

# The 7 o'clock run: yesterday's summary for every organization with agent work, the missed mornings recovered,
# the summaries past 90 days deleted.
RSpec.describe Agents::DailySummaryJob do
  let(:organization) { create(:organization) }
  let(:project) { create(:project, organization:) }

  around { |example| travel_to(Time.zone.local(2026, 11, 30, 7)) { example.run } }

  def released(at)
    ticket = create(:ticket, organization:, project:, with_agent_workflow: true)
    ticket.agent_workflow.update!(created_at: at - 1.day, completed_at: at)
  end

  it "is scheduled every morning at 7" do
    task = YAML.load_file(Rails.root.join("config/recurring.yml"), aliases: true).fetch("production").fetch("agents_daily_summary")

    expect(task).to include("class" => described_class.name, "schedule" => "every day at 7am")
  end

  it "writes no summary on an empty day" do
    project

    expect { described_class.perform_now }.not_to change(Agents::DailySummary, :count)
  end

  it "writes yesterday once, however many times it runs" do
    released(Time.zone.local(2026, 11, 29, 15))

    2.times { described_class.perform_now }

    expect(Agents::DailySummary.pluck(:organization_id, :day)).to eq([ [ organization.id, Date.new(2026, 11, 29) ] ])
  end

  it "recovers a morning it missed, and leaves alone the days before its window" do
    released(Time.zone.local(2026, 11, 28, 15))
    released(Time.zone.local(2026, 11, 20, 15))

    described_class.perform_now

    expect(Agents::DailySummary.pluck(:day)).to eq([ Date.new(2026, 11, 28) ])
  end

  it "writes only closed days when it runs late in the evening" do
    released(Time.zone.local(2026, 11, 29, 15))
    released(Time.zone.local(2026, 11, 30, 10))

    travel 16.hours
    described_class.perform_now

    expect(Agents::DailySummary.pluck(:day)).to eq([ Date.new(2026, 11, 29) ])
    expect(Agents::DailySummaryLine.count).to eq(1)
  end

  it "writes the day it is given" do
    released(Time.zone.local(2026, 11, 20, 15))

    described_class.perform_now(day: "2026-11-20")

    expect(Agents::DailySummary.pluck(:day)).to eq([ Date.new(2026, 11, 20) ])
  end

  it "deletes the summaries past their 90 days, lines included" do
    old = Agents::DailySummary.create!(organization:, day: Date.new(2026, 8, 31))
    ticket = create(:ticket, organization:, project:)
    old.lines.create!(kind: "started", ticket:, project:)
    kept = Agents::DailySummary.create!(organization:, day: Date.new(2026, 9, 1))

    described_class.perform_now

    expect(Agents::DailySummary.all).to eq([ kept ])
    expect(Agents::DailySummaryLine.count).to eq(0)
  end
end
