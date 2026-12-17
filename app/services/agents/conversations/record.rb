# frozen_string_literal: true

module Agents
  module Conversations
    class Record < ApplicationService
      include ::Ingest::PiiScrubbing

      class Invalid < StandardError; end

      def initialize(host:, attempt:, payload:)
        @host = host
        @attempt = attempt
        @messages = payload["messages"]
        @truncated = payload["truncated"]
      end

      def call
        return conflict unless @attempt.host_id == @host.id

        raise Invalid unless @messages.is_a?(Array) && @messages.size.between?(1, 500)
        raise Invalid unless [ true, false ].include?(@truncated)

        rows = @messages.map { |item| clean(item) }
        raise Invalid if JSON.generate(rows).bytesize > AttemptConversation::MAX_BYTES

        @attempt.with_lock do
          next conflict unless @attempt.status_running?

          snapshot = AttemptConversation.find_or_initialize_by(attempt: @attempt)
          snapshot.update!(messages: rows, truncated: @truncated)
          Result.ok({ count: rows.size })
        end
      rescue Invalid
        Result.err(AppError.new("Invalid conversation", code: "R422-CONV-001", status: :unprocessable_content))
      end

      private

      def clean(item)
        raise Invalid unless item.is_a?(Hash) && %w[user assistant tool system].include?(item["role"])

        text = item["text"]
        raise Invalid unless text.is_a?(String) && text.length.between?(1, 8000) && !text.include?("\0")

        safe = scrub_message(text)
        @truncated = true if safe != text
        { role: item["role"], text: safe }
      end

      def conflict
        Result.err(AppError.new("Attempt not active on this host", code: "R409-CONV-001", status: :conflict))
      end
    end
  end
end
