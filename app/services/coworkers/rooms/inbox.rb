# frozen_string_literal: true

module Coworkers
  module Rooms
    # The caller locks the device and the API session for the entire transaction.
    class Inbox < ApplicationService
      KEYS = %w[event_id message_id recipient_id].freeze
      RESPONSE = %w[action observed_at reply].freeze

      def initialize(device:, operation:, input:)
        @device = device
        @operation = operation
        @input = input
      end

      def call
        return missing unless local_mac?
        return page if @operation == :inbox
        return missing unless %i[arrive accept].include?(@operation)
        return missing unless KEYS.all? { |key| uuid?(@input[key]) }

        event = records.lock.find(@input.fetch("event_id"))
        return missing unless event.message_id == @input["message_id"] && event.recipient_id == @input["recipient_id"]
        expected = @operation == :accept && event.action ? KEYS + RESPONSE : KEYS
        return missing unless @input.keys.sort == expected.sort && allowed?(event)

        acknowledge(event)
      rescue ActiveRecord::RecordNotFound
        missing
      end

      private

      def local_mac?
        Rails.env.local? && !Coworkers.remote? && @device.purpose == "mac" && !@device.revoked_at?
      end

      def acknowledge(event)
        event.update!(arrived_at: Time.current) if @operation == :arrive && !event.arrived_at
        return missing unless event.arrived_at

        if @operation == :accept
          proof = event.action ? observation(event) : {}
          return missing unless proof

          event.update!(**proof, accepted_at: [ event.arrived_at, Time.current ].max) unless event.accepted_at
        end
        data = event.envelope.merge(status: event.accepted_at ? "accepted" : "arrived")
        data.merge!(action: event.action, reply: event.reply, observed_at: event.observed_at.utc.iso8601) if event.reply
        Result.ok(data)
      end

      def observation(event)
        return unless @input["action"] == event.action && %w[reading standing_by paused].include?(@input["reply"])

        value = @input["observed_at"]
        return unless value.is_a?(String) && value.bytesize == 20

        observed_at = Time.iso8601(value).utc
        return unless value == observed_at.iso8601 && observed_at.to_i.between?(event.arrived_at.to_i, Time.current.to_i)
        return if event.accepted_at && (event.observed_at != observed_at || event.reply != @input["reply"])

        { observed_at:, reply: @input["reply"] }
      rescue ArgumentError
        nil
      end

      def records
        RoomEvent.where(device_id: @device.id, account_id: @device.account_id, organization_id: @device.organization_id, withdrawn_at: nil)
      end

      def page
        cursor = @input["cursor"]
        return missing unless (cursor.nil? || uuid?(cursor)) && supported?

        # Rotate all unacknowledged IDs. A new lower UUID or late commit can never fall behind a high-water mark.
        pending = records.pending.order(:updated_at, :created_at, :id)
        pending = pending.where(action: nil) unless @input["capabilities"]
        pending = pending.where(action: "status_v1") if @input["paused"]
        event = pending.where.not(id: cursor).lock.first if cursor
        event ||= pending.lock.first
        return Result.ok({ events: [], cursor: nil }) unless event && allowed?(event)

        event.touch
        data = event.envelope.merge(team_id: event.team_id, action: event.action).compact
        Result.ok({ events: [ data ], cursor: event.id })
      end

      def supported?
        return true if (@input.keys - [ "cursor" ]).empty?

        (@input.keys - %w[cursor capabilities paused]).empty? && @input["capabilities"] == [ "status_v1" ] &&
          [ true, false ].include?(@input["paused"])
      end

      def allowed?(event)
        result = Receipt.call(account: @device.account, organization: @device.organization, channel: event.channel, event:)
        event.update!(withdrawn_at: Time.current) if result.err? && !event.accepted_at
        result.ok?
      end

      def uuid?(value) = value.is_a?(String) && Assignments::Claim::UUID.match?(value)

      def missing
        Result.err(AppError.new("Conversation event unavailable", code: "R404-COWORKERS-023", status: :not_found))
      end
    end
  end
end
