# frozen_string_literal: true

module Cli
  module V1
    module Coworkers
      module MacApi
        extend ActiveSupport::Concern
        include CoworkerApi

        included do
          before_action :require_mac_site
        end

        private

        # A development site serves only this same computer. A public one must have opened itself to Macs.
        def require_mac_site
          response.headers["Cache-Control"] = "no-store"
          return if ::Coworkers.macs? && (Rails.env.local? ? LocalApi.same_computer?(request) : request.ssl?)

          render_error("R404-COWORKERS-001", "Coworkers is not available", status: :not_found)
        end

        # Never accept a device credential in the URL or an identity from a request parameter.
        def pairing_params
          @pairing_params ||= ActionController::Parameters.new(request.request_parameters)
                                                           .permit(:confirmed, :replace, :device_token, :expected_account_id, :expected_organization_id)
        end

        def pairing
          ::Coworkers::MacPairing.new(account: Current.account, organization: Current.organization,
                                       token: pairing_params[:device_token])
        end

        def respond_to_pairing(result)
          return render_error(result.error.code, result.error.message, status: result.error.status) if result.err?
          return render_no_content unless result.value

          receipt = result.value
          data = MacPairingSerializer.new(receipt.device).serializable_hash
          receipt.created ? render_created(data) : render_ok(data)
        end
      end
    end
  end
end
