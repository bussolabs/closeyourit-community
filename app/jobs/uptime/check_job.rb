# frozen_string_literal: true

module Uptime
  # Serialize enqueue and measurement on the primary database, independently of queue leases.
  class CheckJob < ApplicationJob
    queue_as :uptime

    self.enqueue_after_transaction_commit = false
    limits_concurrency to: 1, key: ->(monitor_id) { "uptime:check:#{monitor_id}" }, on_conflict: :discard

    around_enqueue do |job, enqueue|
      self.class.with_monitor_lock(job.arguments.first) do
        enqueue.call unless pending_check?
      end
    end

    # All processes lock on primary, even though pending jobs live in the separate queue DB.
    # The queue insert commits before unlock; no cross-database transaction is required.
    # Session locks cover measurement and notifications without wrapping them in a transaction.
    # Always release on the same connection, including on errors. CYRA-1226
    def self.with_monitor_lock(monitor_id)
      key = Digest::SHA256.digest("uptime:check:#{monitor_id}").unpack1("q>")
      ApplicationRecord.connection_pool.with_connection do |connection|
        # A slow check must not delay dispatch for unrelated sites.
        return unless connection.select_value("SELECT pg_try_advisory_lock(#{key})")

        begin
          yield
        ensure
          connection.execute("SELECT pg_advisory_unlock(#{key})")
        end
      end
    end

    def perform(monitor_id)
      self.class.with_monitor_lock(monitor_id) do
        monitor = Uptime::Monitor.uncached { Uptime::Monitor.active.find_by(id: monitor_id) }
        return unless monitor&.check_due?

        result = Uptime::Ping.call(monitor: monitor)
        Uptime::RecordCheck.call(monitor: monitor, result: result)
      end
    end

    private

    def pending_check?
      SolidQueue::Job.uncached do
        SolidQueue::Job.where(class_name: self.class.name, concurrency_key: concurrency_key, finished_at: nil)
          .where.not(id: SolidQueue::FailedExecution.select(:job_id)).exists?
      end
    end
  end
end
