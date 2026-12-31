# frozen_string_literal: true

module Coworkers
  module Rooms
    # Called inside the device and event locks, never with a chat form nonce.
    class Receipt < Operation
      private

      def writing? = false

      def execute
        lock_audience
        super
      end

      def perform
        event = @options.fetch(:event)
        return unavailable unless event.team_id == @entry.team_id && event.device_id == @routing.device_id

        message = authorized_messages.select(:id, :coworker_project_id).where(author_id: @account.id).find(event.message_id)
        return unavailable unless @routing.recipient(event, message.coworker_project_id)

        Result.ok(true)
      end
    end
  end
end
