# frozen_string_literal: true

module Cli
  module V1
    module Coworkers
      class AssignmentsController < Cli::V1::BaseController
        include LocalApi
        PAGE = 20

        def index
          page = params[:page].to_s.to_i.clamp(1, 100_000)
          rows = records.order(created_at: :desc, id: :desc).offset((page - 1) * PAGE).limit(PAGE + 1).to_a
          presenter = ::Coworkers::Assignments::Presentation.new
          render_ok(rows.first(PAGE).map { |record| presenter.summary(record) }, meta: { page:, more: rows.size > PAGE })
        end

        def show
          render_ok(::Coworkers::Assignments::Presentation.new.detail(records.find(params[:id])))
        end

        def cancel
          result = ::Coworkers::Assignments::Cancel.call(organization: Current.organization, account: Current.account,
                                                         puck: assignment_puck, id: params[:id])
          return render_error(result.error.code, result.error.message, status: result.error.status) if result.err?

          render_ok(::Coworkers::Assignments::Presentation.new.detail(result.value))
        end

        private

        # Roles stay out of legacy chats. Access verifies the current team, project and grant for each assignment.
        def assignment_puck
          coworker_puckies.find_by(id: params[:coworker_id]) ||
            ::Coworkers::Puck.where(organization: Current.organization, role_enabled: true).where.not(team_id: nil)
                             .find(params[:coworker_id])
        end

        def records
          ::Coworkers::Assignments::Access.new(organization: Current.organization, account: Current.account,
                                                puck: assignment_puck).records.preload(:run, :proposal, :organization, :events)
        end
      end
    end
  end
end
