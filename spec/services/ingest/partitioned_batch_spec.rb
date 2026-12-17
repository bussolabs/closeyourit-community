# frozen_string_literal: true

require "rails_helper"
require "timeout"

RSpec.describe Ingest::PartitionedBatch do
  self.use_transactional_tests = false
  let!(:organization) { create(:organization) }
  let!(:project) { create(:project, organization:) }

  after { organization.destroy! if organization.persisted? }

  it "inserts once when independent connections retry across monthly partitions" do
    ready = Queue.new
    start = Queue.new
    event_id = SecureRandom.uuid
    now = Time.current.utc.beginning_of_month + 5.days
    threads = [ now, now.next_month ].map do |time|
      Thread.new do
        ApplicationRecord.connection_pool.with_connection do
          row = { project_id: project.id, event_id:, created_at: time, occurred_at: time, message: "one delivery", level: "info" }
          ready << true
          start.pop
          described_class.insert(Logs::Entry, [ row ]).count
        end
      end
    end
    counts = Timeout.timeout(15) do
      2.times { ready.pop }
      2.times { start << true }
      threads.map(&:value)
    end
    expect(counts.sort).to eq([ 0, 1 ])
    expect(project.logs_entries.count).to eq(1)
  ensure
    threads&.each { |thread| thread.kill if thread.alive? }
    threads&.each(&:join)
  end

  it "rejects a mixed batch before inserting any rows" do
    rows = [ project.id, SecureRandom.uuid ].map { |project_id| { project_id:, event_id: SecureRandom.uuid } }
    expect { described_class.insert(Logs::Entry, rows) }.to raise_error(ArgumentError, "Mixed project batch")
    expect(project.logs_entries.count).to eq(0)
  end
end
