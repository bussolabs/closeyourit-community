# frozen_string_literal: true

module Cli
  module V1
    module Coworkers
      class MacHeartbeatsController < Cli::V1::BaseController
        include MacApi

        def create
          respond_to_pairing(pairing.heartbeat(params[:coworker_mac_id]))
        end
      end
    end
  end
end
