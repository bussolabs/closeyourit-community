# frozen_string_literal: true

module Cli
  # The app checks before sign-in. Only require versions already available in the corresponding store.
  class AppVersionsController < Cli::Api::BaseController
    MINIMUM = { ios: nil, macos: nil }.freeze

    def show
      response.headers["Cache-Control"] = "no-store"
      # An invalid policy must preserve the last valid answer stored on the device.
      return head :service_unavailable unless valid_policy?

      render_ok({ minimum: MINIMUM.values.all?(&:nil?) ? nil : MINIMUM })
    end

    private

    def valid_policy?
      MINIMUM.is_a?(Hash) && MINIMUM.size == 2 && %i[ios macos].all? do |platform|
        MINIMUM.key?(platform) && (MINIMUM[platform].nil? || /\A\d{1,9}\.\d{1,9}\.\d{1,9}\z/.match?(MINIMUM[platform].to_s))
      end
    end
  end
end
