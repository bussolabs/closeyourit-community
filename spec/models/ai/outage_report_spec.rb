# frozen_string_literal: true

require "rails_helper"

RSpec.describe Ai::OutageReport do
  let(:project) { create(:project) }
  let(:configuration) do
    CloseYourIt::Configuration.new.tap do |config|
      config.endpoint_url = "https://reports.test"
      config.token = "test"
      config.project_id = project.id
      config.before_send = ->(payload) { described_class.prepare_payload(payload) }
    end
  end
  let(:url) { "https://reports.test/api/v1/projects/#{project.id}/events" }
  let(:error) do
    Ai::ServiceUnavailable.new("down", code: "R503-LLM-001", status: :service_unavailable,
                              organization_key: project.organization_id, service: "llm")
  end

  it "keeps unsent reports through recovery and deduplicates replay at the actual error collector" do
    Ai::Outage.failed(error, report: true)
    report = described_class.last
    Ai::Outage.recovered(service: "llm", organization_key: project.organization_id)
    request = stub_request(:post, url).to_return do |req|
      Errors::Ingest::Record.call(project: project, payload: JSON.parse(req.body))
      { status: 200, body: "{}" }
    end

    described_class.deliver_pending(configuration: configuration)
    expect(report.reload.delivered_at).to be_present
    report.update!(delivered_at: nil) # Simulate an interrupted acknowledgment after ingestion.
    described_class.deliver_pending(configuration: configuration)

    expect(request).to have_been_requested.twice
    expect(project.error_events.where(event_id: report.event_id).count).to eq(1)
    expect(project.error_groups.sum(:events_count)).to eq(1)
    expect(report.reload.delivered_at).to be_present
  end

  it "keeps timeout and rejected deliveries pending for a later process" do
    Ai::Outage.failed(error, report: true)
    stub_request(:post, url).to_timeout
    described_class.deliver_pending(configuration: configuration)
    expect(described_class.last.delivered_at).to be_nil

    stub_request(:post, url).to_return(status: 503)
    described_class.deliver_pending(configuration: configuration)
    expect(described_class.last.delivered_at).to be_nil
  end

  it "changes only the dedicated incident notice, in both supported exception shapes" do
    event_id = "a" * 32
    values = [ { "type" => "Ai::OutageNotice", "value" => "[ai-outage:#{event_id}] down" } ]
    [ values, { "values" => values } ].each do |exceptions|
      expect(described_class.prepare_payload("exception" => exceptions).fetch("event_id")).to eq(event_id)
    end
    payload = { "kind" => "error", "event_id" => "original", "exception" => [ { "type" => "NoMethodError", "value" => "bug" } ] }
    expect(described_class.prepare_payload(payload.deep_dup)).to eq(payload)
  end
end
