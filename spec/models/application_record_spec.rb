# frozen_string_literal: true

require "rails_helper"

RSpec.describe ApplicationRecord do
  self.use_transactional_tests = false
  include StalePreparedPlan

  let(:connection) { described_class.lease_connection }

  it "clears prepared statements only after a complete rollback and retries once" do
    attempts = 0
    expect(connection).to receive(:clear_cache!).once do
      expect(connection.open_transactions).to eq(0)
    end
    value = described_class.recoverable_transaction do
      attempts += 1
      raise stale_prepared_plan if attempts == 1

      :saved
    end
    expect(value).to eq(:saved)
    expect(attempts).to eq(2)
  end

  it "propagates a persistent stale plan after one retry" do
    attempts = 0
    expect do
      described_class.recoverable_transaction do
        attempts += 1
        raise stale_prepared_plan
      end
    end.to raise_error(ActiveRecord::PreparedStatementCacheExpired)
    expect(attempts).to eq(2)
  end

  it "does not retry other messages or error classes" do
    [ stale_prepared_plan("another feature"), ActiveRecord::StatementInvalid.new("cached plan must not change result type") ].each do |error|
      attempts = 0
      expect do
        described_class.recoverable_transaction do
          attempts += 1
          raise error
        end
      end.to raise_error(error.class)
      expect(attempts).to eq(1)
    end
  end

  it "leaves rollback and cache cleanup to the outer transaction without retrying" do
    expect(connection).to receive(:clear_cache!).once.and_call_original
    attempts = 0
    expect do
      described_class.transaction do
        described_class.recoverable_transaction do
          attempts += 1
          raise stale_prepared_plan
        end
      end
    end.to raise_error(ActiveRecord::PreparedStatementCacheExpired)
    expect(attempts).to eq(1)
  end

  it "never repeats delivery once transmission has started" do
    delivery = double("delivery")
    expect(delivery).to receive(:call).once.and_raise(stale_prepared_plan)
    expect(connection).to receive(:clear_cache!).once.and_call_original
    expect do
      described_class.recoverable_transaction(deliver: delivery) { :prepared }
    end.to raise_error(ActiveRecord::PreparedStatementCacheExpired)
  end

  it "does not retry an error raised after the transaction has committed" do
    attempts = 0
    allow(connection).to receive(:transaction).and_wrap_original do |original, &block|
      original.call(&block)
      raise stale_prepared_plan
    end
    expect(connection).not_to receive(:clear_cache!)
    expect do
      described_class.recoverable_transaction { attempts += 1 }
    end.to raise_error(ActiveRecord::PreparedStatementCacheExpired)
    expect(attempts).to eq(1)
  end

  it "recovers a real PostgreSQL result shape change without retaining partial writes" do
    connection.execute("CREATE TEMP TABLE stale_plan_probe (id integer)")
    connection.execute("INSERT INTO stale_plan_probe VALUES (1)")
    binds = [ ActiveRecord::Relation::QueryAttribute.new("id", 1, ActiveRecord::Type::Integer.new) ]
    query = -> { connection.exec_query("SELECT * FROM stale_plan_probe WHERE id = $1", "probe", binds, prepare: true) }
    query.call
    connection.execute("ALTER TABLE stale_plan_probe ADD COLUMN extra integer")
    attempts = 0
    result = described_class.recoverable_transaction do
      attempts += 1
      connection.execute("INSERT INTO stale_plan_probe (id) VALUES (2)")
      query.call
    end
    expect(attempts).to eq(2)
    expect(result.columns).to eq(%w[id extra])
    expect(connection.select_value("SELECT COUNT(*) FROM stale_plan_probe WHERE id = 2")).to eq(1)
  ensure
    connection.execute("DROP TABLE IF EXISTS stale_plan_probe")
    connection.clear_cache!
  end
end
