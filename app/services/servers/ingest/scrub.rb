# frozen_string_literal: true

module Servers
  module Ingest
    # Remove recognizable secrets before serialization, preserving the agent's field semantics.
    class Scrub < ApplicationService
      include ::Ingest::PiiScrubbing

      def initialize(payload:)
        @payload = payload
      end

      def call = scrub_value(@payload)

      def scrub_value(value)
        value.is_a?(String) ? scrub_secrets(value) : super
      end

      def scrub_entry(_key, value) = scrub_value(value)
    end
  end
end
