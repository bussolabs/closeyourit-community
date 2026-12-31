# frozen_string_literal: true

module Coworkers
  module Rooms
    class Download < Operation
      FileData = Data.define(:filename, :payload)

      private

      def writing? = false

      def perform
        return unavailable unless @options[:file_id].is_a?(String)

        row = RoomFile.where(message_id: authorized_messages.select(:id), id: @options[:file_id])
        file = row.pick(:filename, :payload)
        return unavailable unless file

        Result.ok(FileData.new(*file))
      end
    end
  end
end
