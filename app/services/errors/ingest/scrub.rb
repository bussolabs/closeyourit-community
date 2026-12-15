# frozen_string_literal: true

require "uri"

module Errors
  module Ingest
    # Apply the error channel privacy policy before any durable staging or derived fields.
    class Scrub < ApplicationService
      include ::Ingest::PiiScrubbing

      # Preserve an existing typed placeholder after Bearer.
      BEARER = /\bBearer\s+(?!\[FILTERED:[a-z0-9_]+\](?![^\s,;]))[^\s,;]+/i
      URL = %r{https?://[^\s<>"']+}i
      TRACE_KEYS = %w[span_id parent_span_id].freeze

      def initialize(payload:)
        @payload = payload
      end

      def call
        clean(@payload)
      end

      private

      def clean(value, path = [])
        case value
        when Hash
          value.each_with_object({}) do |(key, item), result|
            result[key] = clean_entry(key, item, path)
          end
        when Array then value.map { |item| clean(item, path) }
        when String
          # Parse userinfo before email redaction can destroy URL boundaries.
          text = value.gsub(URL) { |url| safe_url(url) }
          # The common scrubber handles recognizable values across channels.
          scrub_message(text).gsub(BEARER, REDACTED)
        else value
        end
      end

      def clean_entry(key, item, path)
        protocol_id = path == %w[contexts trace] && TRACE_KEYS.include?(key) && item.is_a?(String) && item.match?(/\A[0-9a-f]{16}\z/i)
        name = privacy_key(key)
        return REDACTED if private_field?(name, path) || (sensitive_key?(key) && !protocol_id)
        return scrub_query_string(item) if path == [ "request" ] && name == "query_string" && item.is_a?(String)

        item = strip_query(item) if url_key?(name) && item.is_a?(String)
        clean(item, path + [ name ])
      end

      # Apply structural rules before staging, also to numbered copies of sections and fields.
      # Canonical fields keep their existing removal policy in Normalize. CYRA-1218
      def private_field?(name, path)
        (path == [ "user" ] && %w[email ip_address username].include?(name)) ||
          (path == [ "request" ] && %w[cookies env].include?(name)) ||
          (path == %w[request headers] && sensitive_header?(name))
      end

      def safe_url(value)
        uri = URI.parse(value)
        uri.user = nil
        uri.password = nil
        uri.query = nil
        uri.fragment = nil
        uri.to_s
      rescue URI::InvalidURIError
        REDACTED
      end
    end
  end
end
