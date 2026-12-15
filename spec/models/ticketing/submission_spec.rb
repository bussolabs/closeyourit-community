# frozen_string_literal: true

require "rails_helper"
require "timeout"

RSpec.describe Ticketing::Submission do
  self.use_transactional_tests = false

  let(:account) { create(:account) }
  let(:organization) { create(:organization) }
  let(:arguments) { { account:, organization:, request_id: SecureRandom.uuid, fingerprint: "same" } }

  after do
    organization.destroy!
    account.destroy!
  end

  it "runs the write once across simultaneous PostgreSQL connections" do
    input = arguments
    ready = Queue.new
    start = Queue.new
    writes = Queue.new
    threads = 2.times.map do
      Thread.new do
        ApplicationRecord.connection_pool.with_connection do
          ready << true
          start.pop
          described_class.deliver(**input) do
            writes << true
            Result.ok(input.fetch(:account))
          end
        end
      end
    end

    results = Timeout.timeout(10) do
      2.times { ready.pop }
      2.times { start << true }
      threads.map(&:value)
    end
    expect(results.map(&:id).uniq.size).to eq(1)
    expect(writes.size).to eq(1)
  ensure
    threads.each { |thread| thread.kill.join }
  end

  it "rolls back both the receipt and the write if the transaction fails" do
    input = arguments
    expect do
      described_class.transaction do
        described_class.deliver(**input) { Result.ok(create(:account)) }
        raise ActiveRecord::Rollback
      end
    end.not_to change(Accounts::Account, :count)
    expect(described_class.exists?(request_id: input.fetch(:request_id))).to be(false)
  end
end
