# frozen_string_literal: true

module Ai
  # Transactional outbox. A replay after a crash uses the same event_id, which the error ingest
  # deduplicates; an incident closing cannot erase an undelivered report. CYRA-1281
  class OutageReport < ApplicationRecord
    def self.deliver_pending(configuration: CloseYourIt.configuration)
      return unless configuration.enabled?

      where(delivered_at: nil).order(:id).limit(100).pluck(:id).each do |id|
        transaction do
          report = where(id: id, delivered_at: nil).lock("FOR UPDATE SKIP LOCKED").first
          next unless report

          report.deliver(configuration)
        end
      end
    end

    # capture_exception is fire-and-forget in SDK 0.10.2. Use its synchronous transport and mark
    # delivery only after HTTP acceptance, so process termination cannot lose an in-memory send.
    def deliver(configuration)
      notice = OutageNotice.new("[ai-outage:#{event_id}] AI #{service} unavailable for #{organization_key} since #{started_at.iso8601}")
      event = CloseYourIt::ErrorEvent.from_exception(notice, configuration: configuration, handled: true)
      payload = event.to_h.merge("event_id" => event_id)
      payload = configuration.before_send.call(payload) if configuration.before_send
      return unless payload

      response = CloseYourIt::Transport.new(configuration).send_event(payload, path: event.ingest_path(configuration.project_id))
      update!(delivered_at: Time.current) if response.is_a?(Net::HTTPSuccess)
    end

    # Native and Sentry-compatible payloads use these two exception shapes. Only our dedicated
    # notice receives a stable ID; no client failure or unrelated log is suppressed.
    def self.prepare_payload(payload)
      exceptions = payload["exception"]
      exceptions = exceptions["values"] if exceptions.is_a?(Hash)
      notice = Array(exceptions).find { |entry| entry.is_a?(Hash) && entry["type"] == "Ai::OutageNotice" }
      event_id = notice&.fetch("value", "").to_s[/\A\[ai-outage:([0-9a-f]{32})\]/, 1]
      payload["event_id"] = event_id if event_id
      payload
    end
  end
end
