# frozen_string_literal: true

require "rails_helper"

RSpec.describe Alerting::EvaluateJob do
  it "gira sulla coda :alerts" do
    expect(described_class.new.queue_name).to eq("alerts")
  end

  it "delega ad Alerting::Evaluate con gli argomenti ricevuti" do
    allow(Alerting::Evaluate).to receive(:call).and_return(Result.ok(0))

    described_class.perform_now(
      event_type: "error_new", subject_type: "Errors::Group", subject_id: "sid",
      project_id: "pid", environment: "production", level: 3
    )

    expect(Alerting::Evaluate).to have_received(:call)
      .with(hash_including(event_type: "error_new", subject_type: "Errors::Group",
                           subject_id: "sid", project_id: "pid", environment: "production", level: 3))
  end

  # CYRA-1208 — the episode instant passes through untouched; a job queued before the release has none.
  it "passes the episode instant, nil when the job does not carry it" do
    allow(Alerting::Evaluate).to receive(:call).and_return(Result.ok(0))

    described_class.perform_now(event_type: "server_down", subject_type: "Servers::Host", subject_id: "h1",
                                project_id: nil, episode_ms: 1_700_000_000_123)
    described_class.perform_now(event_type: "server_down", subject_type: "Servers::Host", subject_id: "h2",
                                project_id: nil)

    expect(Alerting::Evaluate).to have_received(:call).with(hash_including(subject_id: "h1", episode_ms: 1_700_000_000_123))
    expect(Alerting::Evaluate).to have_received(:call).with(hash_including(subject_id: "h2", episode_ms: nil))
  end

  it "turns an instant into exact epoch ms" do
    expect(described_class.episode_ms(Time.zone.at(1_700_000_000, 123_456, :usec))).to eq(1_700_000_000_123)
    expect(described_class.episode_ms(nil)).to be_nil
  end
end
