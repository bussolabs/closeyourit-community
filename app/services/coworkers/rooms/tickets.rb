# frozen_string_literal: true

module Coworkers
  module Rooms
    class Tickets < Operation
      private

      def writing? = false

      def perform
        query = @options[:query] || ""
        return unavailable unless query.is_a?(String) && query.valid_encoding? && !query.include?("\0") && query.size <= 100
        return unavailable unless @audience.message_id(@options[:token])

        Result.ok(ticket_access.choices(query.strip, @routing))
      end
    end
  end
end
