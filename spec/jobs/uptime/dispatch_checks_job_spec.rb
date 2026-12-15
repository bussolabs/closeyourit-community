# frozen_string_literal: true

require "rails_helper"

RSpec.describe Uptime::DispatchChecksJob, type: :job do
  include ActiveJob::TestHelper

  it "accoda un CheckJob per ogni monitor scaduto, non per i recenti/pausati" do
    travel_to(Time.utc(2026, 6, 26, 12)) do
      overdue = create(:uptime_monitor, interval_seconds: 60, last_checked_at: 2.minutes.ago)
      create(:uptime_monitor, interval_seconds: 60, last_checked_at: 5.seconds.ago)   # recente
      create(:uptime_monitor, :paused, interval_seconds: 60, last_checked_at: nil)     # pausato

      expect { described_class.perform_now }
        .to have_enqueued_job(Uptime::CheckJob).with(overdue.id).exactly(:once)
    end
  end

  it "keeps one pending check even when a queue lease expires" do
    monitor = create(:uptime_monitor, interval_seconds: 60)
    job = Uptime::CheckJob.new(monitor.id)
    adapter = ActiveJob::QueueAdapters::SolidQueueAdapter.new
    allow(Uptime::CheckJob).to receive(:queue_adapter).and_return(adapter)
    job.enqueue
    SolidQueue::Semaphore.find_by!(key: job.concurrency_key).destroy!
    3.times { Uptime::CheckJob.perform_later(monitor.id) }
    expect(SolidQueue::Job.where(concurrency_key: job.concurrency_key).count).to eq(1)
  end

  it "does not treat failed executions as pending" do
    allow(Uptime::CheckJob).to receive(:queue_adapter).and_return(ActiveJob::QueueAdapters::SolidQueueAdapter.new)
    monitor = create(:uptime_monitor)
    described_class.perform_now
    job = SolidQueue::Job.find_by!(class_name: "Uptime::CheckJob")
    allow(Uptime::Ping).to receive(:call).and_raise("interrupted")
    execution = SolidQueue::ReadyExecution.claim([ "uptime" ], 1, nil).first
    expect { execution.perform }.to raise_error("interrupted")
    expect(SolidQueue::FailedExecution.exists?(job_id: job.id)).to be(true)
    expect { described_class.perform_now }.to change(SolidQueue::Job, :count).by(1)
    expect(monitor.reload.last_checked_at).to be_nil
    allow(Uptime::Ping).to receive(:call).and_call_original
    allow(NetworkGuard).to receive(:resolve).and_return([ "93.184.216.34" ])
    request = stub_request(:get, monitor.url).to_return(status: 200)
    SolidQueue::ReadyExecution.claim([ "uptime" ], 1, nil).first.perform
    expect(request).to have_been_requested.once
    expect(monitor.checks.count).to eq(1)
    expect(monitor.reload).to be_status_up
  end
end
