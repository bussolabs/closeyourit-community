# frozen_string_literal: true

require "rails_helper"

RSpec.describe "Durable AI outage recovery" do
  self.use_transactional_tests = false
  include ActiveJob::TestHelper

  before do
    stub_const("DurableOutageProbeJob", Class.new(ApplicationJob) do
      class << self
        attr_accessor :failure, :effects, :mutex
      end
      self.effects = Hash.new(0)
      self.mutex = Mutex.new
      wait_out_ai_outage

      def perform(marker)
        raise self.class.failure if self.class.failure

        self.class.mutex.synchronize { self.class.effects[marker] += 1 }
      end
    end)
    Ai::WorkItem.delete_all
    Ai::Outage.delete_all
    Ai::OutageReport.delete_all
    allow(CloseYourIt).to receive(:capture_exception)
    allow(CloseYourIt::Transport).to receive(:new).and_return(transport)
    allow(Ai::OutageReport).to receive(:deliver_pending).and_wrap_original do |method|
      method.call(configuration: report_configuration)
    end
  end

  after do
    Ai::WorkItem.delete_all
    Ai::Outage.delete_all
    Ai::OutageReport.delete_all
  end

  let(:transport) { instance_double(CloseYourIt::Transport, send_event: Net::HTTPOK.new("1.1", "200", "OK")) }
  let(:report_configuration) do
    CloseYourIt::Configuration.new.tap do |config|
      config.endpoint_url = "https://reports.test"
      config.token = "test"
      config.project_id = SecureRandom.uuid
    end
  end

  def failure(service: "llm", organization: "platform")
    Ai::ServiceUnavailable.new("unavailable", code: "R503-LLM-001", status: :service_unavailable,
                              organization_key: organization, service: service)
  end

  def final_attempt(marker)
    DurableOutageProbeJob.new(marker).tap do |job|
      job.exception_executions = { [ TransientFailure ].to_s => ApplicationJob::AI_OUTAGE_ATTEMPTS - 1 }
    end
  end

  def concurrently
    ready = Queue.new
    start = Queue.new
    threads = 4.times.map do |index|
      Thread.new do
        ActiveRecord::Base.connection_pool.with_connection do
          ready << true
          start.pop
          yield index
        end
      end
    end
    4.times { ready.pop }
    4.times { start << true }
    threads.each(&:value)
  end

  it "emits exactly one shared notice for concurrent jobs and a new notice only after recovery" do
    DurableOutageProbeJob.failure = failure
    concurrently { |worker| 6.times { |n| final_attempt("#{worker}:#{n}").perform_now } }

    concurrently { Ai::OutageReport.deliver_pending }
    expect(Ai::WorkItem.where(state: "deferred").count).to eq(24)
    expect(transport).to have_received(:send_event).once

    travel 8.days do
      Jobs::PruneFailedExecutionsJob.perform_now
      perform_enqueued_jobs(only: Ai::ExecuteDeferredWorkJob) { Ai::ResumeDeferredWorkJob.perform_now }
      expect(Ai::WorkItem.where(state: "deferred").count).to eq(24)
      expect(transport).to have_received(:send_event).once
    end

    Ai::Outage.recovered(service: "llm", organization_key: "platform")
    final_attempt("new-incident").perform_now
    Ai::OutageReport.deliver_pending
    expect(transport).to have_received(:send_event).twice
  end

  it "keeps distinct organizations and services visible" do
    [ failure, failure(service: "embedding"), failure(organization: "other") ].each do |error|
      Ai::Outage.failed(error, report: true)
    end
    Ai::OutageReport.deliver_pending
    expect(transport).to have_received(:send_event).exactly(3).times
    Ai::Outage.recovered(service: "llm", organization_key: "platform")
    expect(Ai::Outage.where.not(reported_at: nil).count).to eq(2)
  end

  it "reloads retained payloads and completes each effect once despite concurrent sweepers" do
    DurableOutageProbeJob.failure = failure
    24.times { |n| final_attempt(n.to_s).perform_now }
    payloads = Ai::WorkItem.pluck(:payload).map { |payload| JSON.parse(payload.to_json) }
    DurableOutageProbeJob.failure = nil
    Ai::WorkItem.update_all(next_attempt_at: 1.minute.ago)

    concurrently { Ai::ResumeDeferredWorkJob.perform_now }
    expect(enqueued_jobs.count { |job| job["job_class"] == "Ai::ExecuteDeferredWorkJob" }).to eq(24)
    ids = Ai::WorkItem.order(:id).pluck(:id)
    concurrently do |worker|
      ids.each_slice(6).to_a.fetch(worker).each { |id| Ai::ExecuteDeferredWorkJob.perform_now(work_item_id: id) }
    end
    payloads.each { |payload| ActiveJob::Base.execute(payload) }

    expect(Ai::WorkItem.where(state: "completed").count).to eq(24)
    expect(DurableOutageProbeJob.effects.values).to eq(Array.new(24, 1))
  end

  it "retains queued class compatibility, including the existing Wikitech entry job" do
    payload = Wikitech::EmbedEntryJob.new(entry_id: SecureRandom.uuid).serialize
    expect { ActiveJob::Base.execute(JSON.parse(payload.to_json)) }.not_to raise_error
    expect(Ai::WorkItem.find_by!(job_id: payload.fetch("job_id")).state).to eq("completed")
  end

  it "recovers an initial retry when its queue entry is lost in a restart" do
    DurableOutageProbeJob.failure = failure
    DurableOutageProbeJob.perform_now("initial")
    clear_enqueued_jobs
    DurableOutageProbeJob.failure = nil

    travel 2.hours do
      perform_enqueued_jobs(only: Ai::ExecuteDeferredWorkJob) { Ai::ResumeDeferredWorkJob.perform_now }
    end

    expect(DurableOutageProbeJob.effects).to eq("initial" => 1)
    expect(Ai::WorkItem.last.state).to eq("completed")
  end
end
