# frozen_string_literal: true

module Cli
  module V1
    module Coworkers
      module Teams
        class ProjectsController < Cli::V1::BaseController
          include TeamApi
          before_action :require_team_management

          def create
            manage(:link, team_id: params[:coworker_team_id], project_id: params.permit(:project_id)[:project_id])
          end

          def destroy
            manage(:unlink, team_id: params[:coworker_team_id], link_id: params[:id])
          end
        end
      end
    end
  end
end
