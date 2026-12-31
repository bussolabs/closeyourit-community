# frozen_string_literal: true

module Cli
  module V1
    module Coworkers
      class TeamsController < Cli::V1::BaseController
        include TeamApi
        before_action :require_team_management, only: :create

        def index
          teams = ::Coworkers::Teams::Directory.call(account: Current.account, organization: Current.organization,
                                                      page: params[:page].to_s.to_i)
          render_ok(teams.value.rows, meta: teams.value.meta)
        end

        def create
          manage(:create, name: params.permit(:name)[:name])
        end
      end
    end
  end
end
