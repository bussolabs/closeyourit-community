# frozen_string_literal: true

module Cli
  module V1
    # The phones of the person calling (CYRA-1137): the app registers its delivery token after sign-in
    # and removes it at sign-out. Owned data, no permission key: every lookup goes through
    # Current.account, so someone else's phone is a 404. The token never comes back in a response.
    class PushDevicesController < Cli::V1::BaseController
      def index
        devices = session_devices.order(:created_at, :id)
        render_ok(devices.map { |device| serialize(device) })
      end

      def create
        device = ::PushNotifications::Device.register(
          account: Current.account, api_token: Current.api_token, platform: params[:platform], token: params[:token], name: params[:name],
          sandbox: ActiveModel::Type::Boolean.new.cast(params[:sandbox])
        )
        return render_created(serialize(device)) if device.errors.empty?

        render_error("R422-PUSH-001", "Invalid phone registration", status: :unprocessable_content,
                                                                     details: device.errors.to_hash)
      end

      def destroy
        session_devices.find(params[:id]).destroy!
        render_no_content
      end

      private

      def session_devices
        ::PushNotifications::Device.where(account_id: Current.account.id, api_token_id: Current.api_token.id)
      end

      def serialize(device)
        { id: device.id, platform: device.platform, name: device.name, sandbox: device.sandbox,
          registered_at: device.last_registered_at, created_at: device.created_at }
      end
    end
  end
end
