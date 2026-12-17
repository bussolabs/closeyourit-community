# frozen_string_literal: true

require "rails_helper"

RSpec.describe Agents::Workflows::ReleaseOutcomes do
  let(:organization) { create(:organization) }
  let(:project) { create(:project, organization:) }
  let(:ticket) { create(:ticket, organization:, project:, with_agent_workflow: true) }
  let(:workflow) { ticket.agent_workflow }
  let(:start) { Time.utc(2026, 10, 15) }

  def windows(days)
    workflow.assign_attributes(Agents::Workflows::ReleaseWatch.open_attributes(start))
    described_class.new(ticket:, workflow:, now: start + days.days).call
  end

  it "requires verified production and waits until each full interval has elapsed" do
    expect(described_class.new(ticket:, workflow:).call).to be_empty
    expect(windows(6).map(&:ready)).to eq([ false, false ])
    expect(windows(7).map(&:ready)).to eq([ true, false ])
    expect(windows(30).map(&:errors)).to eq([ nil, nil ])
  end

  it "keeps production recurrences on the correct side of each boundary" do
    group = create(:error_group, project:, ticket:)
    [ -10, -1, 0, 7, 30 ].each { |day| create(:error_event, group:, occurred_at: start + day.days) }
    create(:error_event, group:, occurred_at: start, environment: "staging")
    expect(windows(30).map(&:errors)).to eq([ [ 1, 1 ], [ 2, 2 ] ])
  end

  it "compares observed durations without treating missing samples as zero" do
    group = create(:metric_group, project:, ticket:)
    create(:metric_sample, group:, occurred_at: start - 9.days, duration_ms: 240)
    create(:metric_sample, group:, occurred_at: start, duration_ms: 120)
    expect(windows(30).map(&:durations)).to eq([ [ nil, 120.0 ], [ 240.0, 120.0 ] ])
  end

  it "counts explicit product signals only for the linked ticket and project" do
    Types::InstallDefaults.call(organization:)
    project.platforms << Types::Platform.find_by!(organization:, code: "web")
    project.update!(analytics_enabled: true)
    props = Analytics::Ingest::Properties.call(raw: { "ticket_code" => ticket.code })
    create(:pageview, project:, name: "feature_used", properties: props, occurred_at: start)
    create(:pageview, project:, name: "feature_used", properties: {}, occurred_at: start)
    create(:pageview, project:, name: "issue_resolved", properties: props, occurred_at: start + 8.days)
    expect(windows(30).map(&:signals)).to eq([ { "feature_used" => 1, "issue_resolved" => 0 },
                                               { "feature_used" => 1, "issue_resolved" => 1 } ])
  end
end
