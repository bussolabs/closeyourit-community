# frozen_string_literal: true

module PushNotifications
  # Sends one message to every phone of a person (CYRA-1137). A phone Apple or Google no longer knows
  # is removed at the first refusal. Returns a Result like Telegram::Send and never raises: the log
  # line carries counts only, never the text.
  class Send < ApplicationService
    TRANSPORTS = { "ios" => Apns, "android" => Fcm }.freeze

    def initialize(account:, message:)
      @account = account
      @message = message
    end

    def call
      return err("R422-PUSH-002", "Phone message over the size limit") unless @message.within_limit?

      devices = Device.active_for(account: @account, organization_id: @message.organization_id).to_a
      return err("R404-PUSH-001", "No phone registered") if devices.empty?

      counts = Hash.new(0)
      devices.each do |device|
        outcome = TRANSPORTS.fetch(device.platform).call(device: device, message: @message)
        device.destroy if outcome == :gone
        counts[outcome] += 1
      end
      Rails.logger.info("[push_notifications] account_id=#{@account.id} kind=#{@message.kind} " \
                        "sent=#{counts[:sent]} failed=#{counts[:failed]} gone=#{counts[:gone]}")
      counts[:sent].positive? ? Result.ok(counts) : err("R502-PUSH-001", "No phone accepted the notification")
    end

    private

    def err(code, message)
      Result.err(AppError.new(message, code: code, status: :bad_gateway))
    end
  end
end
