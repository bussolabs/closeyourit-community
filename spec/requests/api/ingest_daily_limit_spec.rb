# frozen_string_literal: true

require "rails_helper"

# CYRA-1249 — every project has a daily data limit: past it, ingest answers 429 and the organization
# is told once a day.
RSpec.describe "Ingest daily data limit", type: :request do
  include ActiveJob::TestHelper

  let(:organization) { create(:organization) }
  let(:project) { create(:project, organization:) }
  let(:environment) { create(:environment, organization:).tap { |e| project.environments << e } }
  let(:public_key) do
    Projects::Tokens::Issue.call(project:, name: "SDK", host: "bugs.example.com", environment:).value[:token].public_key
  end
  let(:cache) { ActiveSupport::Cache::MemoryStore.new }
  let(:event) { { "event_id" => "a" * 32, "level" => "error", "message" => "boom" } }

  before { allow(Rails).to receive(:cache).and_return(cache) }

  def envelope = [ { "event_id" => event["event_id"] }, { "type" => "event" }, event ].map(&:to_json).join("\n") + "\n"

  def post_envelope
    post "/api/#{project.id}/envelope", params: envelope,
                                        headers: { "X-Sentry-Auth" => "Sentry sentry_key=#{public_key}, sentry_version=7",
                                                   "CONTENT_TYPE" => "application/x-sentry-envelope" }
  end

  def post_event
    post "/api/v1/projects/#{project.id}/events?sentry_key=#{public_key}", params: event.to_json,
                                                                            headers: { "CONTENT_TYPE" => "application/json" }
  end

  def use_up_the_day
    allow(Ingest::DailyVolume).to receive(:limit_bytes).and_return(envelope.bytesize)
    post_envelope
  end

  it "accepts data within the limit" do
    post_envelope
    expect(response).to have_http_status(:ok)
  end

  it "refuses the Sentry channel once the day's data is over the limit, with a clear reason" do
    use_up_the_day

    post_envelope

    expect(response).to have_http_status(:too_many_requests)
    expect(response.parsed_body.dig("error", "code")).to eq("R429-INGEST-002")
    expect(response.headers["Retry-After"].to_i).to be_between(1, 1.day.to_i)
  end

  it "refuses the v1 channels too" do
    use_up_the_day

    post_event

    expect(response).to have_http_status(:too_many_requests)
    expect(response.parsed_body.dig("error", "code")).to eq("R429-INGEST-002")
  end

  it "does not queue the refused data" do
    use_up_the_day

    expect { post_envelope }.not_to have_enqueued_job(Errors::IngestJob)
  end

  it "tells the organization once a day, not at every refused request" do
    use_up_the_day

    # Separate requests repeat the same authentication queries: not an N+1 of one request.
    expect { Prosopite.pause { 3.times { post_envelope } } }.to have_enqueued_job(Projects::IngestLimitNotifyJob).exactly(:once)
      .with(project.id, Time.current.utc.to_date.iso8601)
  end
end
