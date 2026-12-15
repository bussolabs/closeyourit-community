# frozen_string_literal: true

require "rails_helper"
require "timeout"

RSpec.describe Alerting::Rule, "concurrent notification insertion" do
  self.use_transactional_tests = false

  it "blocks inserts after preparation and rejects them after deletion commits" do
    organization = create(:organization)
    project = create(:project, organization:)
    account = create(:account)
    group = create(:error_group, project:)
    rule = create(:alerting_rule, organization:, project:)
    notification = create(:alerting_notification, organization:, project:, account:, subject: group, rule:)
    prepared = Queue.new
    release = Queue.new
    allow(Alerting::Notification).to receive(:prepare_detachment!).and_wrap_original do |original, relation|
      original.call(relation)
      prepared << true
      release.pop
    end

    deletion = Thread.new do
      ApplicationRecord.connection_pool.with_connection do |connection|
        prepared << connection.select_value("SELECT pg_backend_pid()")
        described_class.find(rule.id).destroy!
      end
    end
    deletion_pid = Timeout.timeout(10) { prepared.pop }
    Timeout.timeout(10) { prepared.pop }

    ApplicationRecord.connection_pool.with_connection do |connection|
      expect(connection.select_value("SELECT pg_backend_pid()")).not_to eq(deletion_pid)
      connection.execute("SET lock_timeout = '100ms'")
      attributes = notification.attributes.except("id").merge("id" => SecureRandom.uuid, "dedup_key" => "concurrent")
      expect { Alerting::Notification.insert_all!([ attributes ]) }.to raise_error(ActiveRecord::LockWaitTimeout)
      release << true
      Timeout.timeout(10) { deletion.value }
      expect { Alerting::Notification.insert_all!([ attributes ]) }.to raise_error(ActiveRecord::InvalidForeignKey)
    ensure
      connection.execute("SET lock_timeout = DEFAULT")
    end

    expect(notification.reload.rule_id).to be_nil
    expect(notification.dedup_key).to eq("detached-notification:#{notification.id}")
  ensure
    release << true if release
    if deletion
      deletion.kill if deletion.alive?
      deletion.join
    end
    allow(Alerting::Notification).to receive(:prepare_detachment!).and_call_original
    organization&.destroy!
    account&.destroy!
  end

  it "waits for an earlier insert to commit and retains that notification too" do
    organization = create(:organization)
    project = create(:project, organization:)
    account = create(:account)
    group = create(:error_group, project:)
    rule = create(:alerting_rule, organization:, project:)
    started = Queue.new
    notification = snapshot = deletion = nil

    ApplicationRecord.connection_pool.with_connection do |connection|
      insertion_pid = connection.select_value("SELECT pg_backend_pid()")
      connection.transaction do
        notification = create(:alerting_notification, organization:, project:, account:, subject: group, rule:,
                                                      body: "Arrived before deletion", read_at: 1.day.ago)
        snapshot = notification.attributes.except("rule_id", "dedup_key")
        deletion = Thread.new do
          ApplicationRecord.connection_pool.with_connection do |other|
            started << other.select_value("SELECT pg_backend_pid()")
            described_class.find(rule.id).destroy!
          end
        end
        deletion_pid = Timeout.timeout(10) { started.pop }
        expect(deletion_pid).not_to eq(insertion_pid)
        # Observe PostgreSQL's lock graph before releasing the inserting transaction.
        Timeout.timeout(10) do
          until connection.select_value("SELECT #{insertion_pid} = ANY(pg_blocking_pids(#{deletion_pid}))")
            Thread.pass
          end
        end
      end
    end

    Timeout.timeout(10) { deletion.value }
    expect(notification.reload.rule_id).to be_nil
    expect(notification.attributes.except("rule_id", "dedup_key")).to eq(snapshot)
    expect(notification.dedup_key).to eq("detached-notification:#{notification.id}")
  ensure
    if deletion
      deletion.kill if deletion.alive?
      deletion.join
    end
    organization&.destroy!
    account&.destroy!
  end
end
