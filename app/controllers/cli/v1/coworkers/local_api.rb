# frozen_string_literal: true

module Cli
  module V1
    module Coworkers
      # Keep the pilot off public servers, even if the existing Coworkers feature is enabled.
      module LocalApi
        extend ActiveSupport::Concern
        include CoworkerApi

        def self.same_computer?(request) = request.local? && %w[127.0.0.1 localhost [::1]].include?(request.host)

        included do
          before_action :require_local_session
        end

        private

        def require_local_session
          response.headers["Cache-Control"] = "no-store"
          return if Rails.env.local? && !::Coworkers.remote? && LocalApi.same_computer?(request)

          render_error("R404-COWORKERS-001", "Coworkers is not available", status: :not_found)
        end
      end
    end
  end
end
