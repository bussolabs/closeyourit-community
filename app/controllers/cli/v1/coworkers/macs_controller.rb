# frozen_string_literal: true

module Cli
  module V1
    module Coworkers
      class MacsController < Cli::V1::BaseController
        include MacApi

        def create
          unless pairing_params[:expected_account_id] == Current.account.id &&
                 pairing_params[:expected_organization_id] == Current.organization.id
            return render_error("R403-COWORKERS-010", "Session identity changed", status: :forbidden)
          end

          respond_to_pairing(pairing.pair(confirmed: pairing_params[:confirmed], replace: pairing_params[:replace] == true))
        end

        def destroy
          respond_to_pairing(pairing.disconnect(params[:id]))
        end
      end
    end
  end
end
