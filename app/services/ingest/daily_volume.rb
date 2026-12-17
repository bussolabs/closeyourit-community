# frozen_string_literal: true

module Ingest
  # Bytes a project sent today against its daily limit (CYRA-1249). One cache key per project and UTC
  # day; when the cache cannot count, data is let through rather than lost.
  module DailyVolume
    DEFAULT_LIMIT_MB = 2048
    KEY_TTL = 2.days

    def self.limit_bytes(project) = (project.daily_ingest_limit_mb.presence || DEFAULT_LIMIT_MB).to_i.megabytes

    # Adds the bytes to today's total and says whether the project is still within its limit.
    def self.admit?(project:, bytes:, at: Time.current)
      total = Rails.cache.increment(key(project, at), bytes, expires_in: KEY_TTL)
      total.nil? || total <= limit_bytes(project)
    end

    # True only for the first refusal of the day, so the notice goes out once.
    def self.first_refusal?(project:, at: Time.current)
      Rails.cache.write("#{key(project, at)}:notified", true, unless_exist: true, expires_in: KEY_TTL) ? true : false
    end

    def self.seconds_until_reset(at = Time.current) = (at.utc.end_of_day - at.utc).ceil

    def self.key(project, at) = "ingest:daily_volume:#{project.id}:#{at.utc.to_date.iso8601}"
    private_class_method :key
  end
end
