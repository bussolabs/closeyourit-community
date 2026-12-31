# frozen_string_literal: true

require "rails_helper"
require "timeout"

RSpec.describe Coworkers::Worker, "usage events" do
  let(:run) { Coworkers::Run.new(kind: "chat", status: "running", output: "", runtime_state: {}, tools: [], tokens_used: 10, tokens_reserved: 100) }

  it "keeps the highest token count, capped at twice the reservation" do
    described_class.apply(run, { "type" => "usage", "tokens" => 5 })
    expect(run.tokens_used).to eq(10)
    described_class.apply(run, { "type" => "usage", "tokens" => 150 })
    expect(run.tokens_used).to eq(150)
    described_class.apply(run, { "type" => "usage", "tokens" => 999 })
    expect(run.tokens_used).to eq(200)
  end

  it "rejects a token count that is not a non-negative integer" do
    [ -1, "50", nil ].each do |tokens|
      expect { described_class.apply(run, { "type" => "usage", "tokens" => tokens }) }.to raise_error(described_class::InvalidEvent)
    end
    expect(run.tokens_used).to eq(10)
  end
end

RSpec.describe Coworkers::Worker, "slot reserved for chats and checks (CYRA-1290)" do
  let(:organization) { create(:organization) }
  let(:account) { create(:account).tap { |a| create(:membership, account: a, organization: organization, role: :owner) } }

  before do
    allow(Coworkers).to receive(:enabled?).and_return(true)
    allow(Coworkers).to receive(:remote?).and_return(true)
    allow(Coworkers).to receive(:worker_organization_id).and_return(organization.id)
    allow(Coworkers).to receive(:worker_account_ids).and_return([ account.id ])
  end

  def queued(kind, input, at)
    Coworkers::Puck.create!(organization: organization, account: account, name: input, instructions: "x")
                   .runs.create!(kind: kind, input: input, created_at: at)
  end

  it "hands the second slot to the waiting chat, not to an older waiting task" do
    working = queued("task", "Working task", 3.minutes.ago)
    expect(described_class.claim).to eq(working)
    waiting = queued("task", "Waiting task", 2.minutes.ago)
    chat = queued("chat", "Hello", 1.minute.ago)
    expect(described_class.claim).to eq(chat)
    expect(waiting.reload.status).to eq("queued")
    described_class.report(id: chat.id, lease_id: chat.reload.worker_lease_id, sequence: 1,
      events: [ { "type" => "result", "success" => true, "output" => "Hello back" }, { "type" => "end", "code" => 0 } ])
    expect(chat.reload).to have_attributes(status: "completed", output: "Hello back")
  end

  it "keeps the second slot free when only tasks wait, and gives it to a check" do
    queued("task", "Working task", 3.minutes.ago)
    described_class.claim
    queued("task", "Waiting task", 2.minutes.ago)
    expect(described_class.claim).to be_nil
    watch = queued("watch", "Check", 1.minute.ago)
    expect(described_class.claim).to eq(watch)
    described_class.report(id: watch.id, lease_id: watch.reload.worker_lease_id, sequence: 1,
      events: [ { "type" => "result", "success" => true, "output" => "" }, { "type" => "end", "code" => 0 } ])
    expect(watch.reload.status).to eq("completed")
  end

  it "still runs two chats together when no task works" do
    queued("chat", "One", 2.minutes.ago)
    queued("chat", "Two", 1.minute.ago)
    expect([ described_class.claim, described_class.claim ].map(&:input)).to eq(%w[One Two])
  end

  it "does not assign expired work even when the preliminary reaper misses it" do
    expired = queued("chat", "Expired", 11.minutes.ago)
    fresh = queued("watch", "Fresh", 1.minute.ago)
    allow(Coworkers::ReapJob).to receive(:perform_now)
    expect(described_class.claim).to eq(fresh)
    expect(expired.reload.status).to eq("queued")
  end

  it "leaves two legacy tasks alone until one finishes" do
    tasks = 2.times.map { |n| queued("task", "Legacy #{n}", 1.minute.ago) }
    tasks.each { |task| task.update!(status: "running", started_at: Time.current, lease_expires_at: 30.seconds.from_now) }
    chat = queued("chat", "Hello", Time.current)
    expect(described_class.claim).to be_nil
    tasks.first.update!(status: "completed")
    expect(described_class.claim).to eq(chat)
  end

  it "continues to the oldest eligible request when the first expires during assignment" do
    travel_to Time.utc(2026, 11, 22, 12) do
      expiring = queued("chat", "Expiring", 599.seconds.ago)
      fresh = queued("watch", "Fresh", 1.minute.ago)
      queued("chat", "Newest", Time.current)
      allow(Coworkers::Limits).to receive(:queue_expired?).and_wrap_original do |original, run|
        # Advance only after selection, as when assignment waits for the row lock.
        travel 2.seconds if run.id == expiring.id && run.status == "queued"
        original.call(run)
      end
      allow(Coworkers::ReapJob).to receive(:perform_now)

      expect(described_class.claim).to eq(fresh)
      expect(expiring.reload.status).to eq("queued")
      Coworkers::Limits.reap(Coworkers::Run.all, leases: true)
      expect(expiring.reload.error_code).to eq(Coworkers::Limits::QUEUE_EXPIRED)
      expect(fresh.reload.status).to eq("running")
    end
  end
end

RSpec.describe Coworkers::Worker, "concurrent assignment and cleanup" do
  self.use_transactional_tests = false

  let(:organization) { create(:organization) }
  let(:account) { create(:account).tap { |a| create(:membership, account: a, organization: organization, role: :owner) } }
  let(:puck) { Coworkers::Puck.create!(organization: organization, account: account, name: "Concurrent", instructions: "x") }

  before do
    puck
    allow(Coworkers).to receive(:enabled?).and_return(true)
    allow(Coworkers).to receive(:remote?).and_return(true)
    allow(Coworkers).to receive(:worker_organization_id).and_return(organization.id)
    allow(Coworkers).to receive(:worker_account_ids).and_return([ account.id ])
    allow(Coworkers::Slack).to receive(:post)
    allow_any_instance_of(Coworkers::Run).to receive(:publish)
  end

  after do
    puck.runs.destroy_all
    puck.destroy!
    organization.destroy!
    account.destroy!
  end

  def together(*operations)
    ready = Queue.new
    go = Queue.new
    threads = operations.map do |operation|
      Thread.new do
        ActiveRecord::Base.connection_pool.with_connection do
          ready << true
          go.pop
          operation.call
        end
      end
    end
    Timeout.timeout(10) do
      operations.size.times { ready.pop }
      operations.size.times { go << true }
      threads.map(&:value)
    end
  ensure
    threads&.each do |thread|
      thread.kill if thread.alive?
      thread.join
    end
  end

  it "claims a chat without waiting on the running task's report lock" do
    task = puck.runs.create!(kind: "task", input: "Long task", status: "running",
      started_at: Time.current, lease_expires_at: 30.seconds.from_now, runtime_deadline_at: 20.minutes.from_now)
    chat = puck.runs.create!(kind: "chat", input: "Chat")

    task.with_lock do
      worker = Thread.new do
        ActiveRecord::Base.connection_pool.with_connection do |connection|
          connection.transaction do
            connection.execute("SET LOCAL lock_timeout = '750ms'")
            described_class.claim&.id
          end
        end
      end
      expect(worker.value).to eq(chat.id)
    end
  end

  it "assigns at most one task and two total runs across simultaneous claims" do
    other = Coworkers::Puck.create!(organization:, account:, name: "Other", instructions: "x")
    [ puck, other ].each { |agent| agent.runs.create!(kind: "task", input: "Task", created_at: 2.minutes.ago) }
    chat = puck.runs.create!(kind: "chat", input: "Chat", created_at: 1.minute.ago)
    results = together(*Array.new(3) { -> { described_class.claim } }).compact
    expect(results.map(&:id).uniq.size).to eq(2)
    expect(results.map(&:kind)).to contain_exactly("task", "chat")
    expect(chat.reload.status).to eq("running")
    expect(Coworkers::Run.where(puck: [ puck, other ], kind: "task", status: "queued").count).to eq(1)
  ensure
    other&.runs&.each(&:destroy!)
    other&.reload&.destroy!
  end

  it "closes and notifies only once when admission and the reaper race" do
    run = puck.runs.create!(kind: "chat", input: "Old", created_at: 11.minutes.ago,
      channel: "slack", channel_ref: { "channel" => "C1", "thread_ts" => "1" })
    broadcasts = Queue.new
    allow_any_instance_of(Coworkers::Run).to receive(:publish) { |record| broadcasts << record.id }
    together(-> { Coworkers::ReapJob.perform_now }, -> { Coworkers::Start.call(puck: puck, kind: "chat", input: "New") })
    expect(run.reload.error_code).to eq(Coworkers::Limits::QUEUE_EXPIRED)
    expect(Coworkers::Slack).to have_received(:post).once
    expect(broadcasts.size).to eq(1)
    expect(broadcasts.pop).to eq(run.id)
  end

  it "keeps cleanup committed and published even when the new request is refused" do
    puck.runs.create!(kind: "watch", input: "Busy")
    expired = puck.runs.create!(kind: "chat", input: "Old", created_at: 11.minutes.ago,
      channel: "slack", channel_ref: { "channel" => "C1", "thread_ts" => "1" })
    broadcasts = []
    allow_any_instance_of(Coworkers::Run).to receive(:publish) { |record| broadcasts << record.id }
    expect { Coworkers::Start.call(puck: puck, kind: "watch", input: "Refused") }.to raise_error(Coworkers::Start::Busy)
    expect(expired.reload.error_code).to eq(Coworkers::Limits::QUEUE_EXPIRED)
    expect(Coworkers::Slack).to have_received(:post).once
    expect(broadcasts).to eq([ expired.id ])
  end

  it "keeps the first closure when a late stop and another cleanup follow queue expiry" do
    run = puck.runs.create!(kind: "chat", input: "Expired", created_at: 11.minutes.ago,
      channel: "slack", channel_ref: { "channel" => "C1", "thread_ts" => "1" })
    Coworkers::ReapJob.perform_now
    ended_at = run.reload.ended_at

    together(-> { run.request_stop! }, -> { Coworkers::Limits.reap(puck.runs) })

    expect(run.reload).to have_attributes(status: "interrupted", error_code: Coworkers::Limits::QUEUE_EXPIRED,
      stop_requested: false, ended_at: ended_at)
    expect(Coworkers::Slack).to have_received(:post).once
  end

  %i[claim stop complete].each do |operation|
    it "rechecks a stale reaper candidate after #{operation} takes the row lock first" do
      run = puck.runs.create!(kind: "chat", input: "Waiting", created_at: 11.minutes.ago)
      selected = Queue.new
      resume = Queue.new
      allow_any_instance_of(Coworkers::Run).to receive(:with_lock).and_wrap_original do |original, *args, &block|
        if Thread.current[:paused_reaper]
          selected << true
          resume.pop
        end
        original.call(*args, &block)
      end
      thread = Thread.new do
        ActiveRecord::Base.connection_pool.with_connection do
          Thread.current[:paused_reaper] = true
          Coworkers::ReapJob.perform_now
        end
      end
      Timeout.timeout(10) { selected.pop }
      case operation
      when :claim
        run.update!(created_at: 1.minute.ago)
        described_class.claim
      when :stop then run.request_stop!
      when :complete then run.update!(status: "completed")
      end
      resume << true
      Timeout.timeout(10) { thread.value }
      expect(run.reload.status).to eq({ claim: "running", stop: "stopped", complete: "completed" }.fetch(operation))
      expect(run.error_code).to be_nil
    ensure
      resume << true
      thread&.kill if thread&.alive?
      thread&.join
    end
  end
end
