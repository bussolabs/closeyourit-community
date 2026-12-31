# frozen_string_literal: true

module Coworkers
  module Goals
    # What stops until the person answers: goals to approve and tasks nobody else can move (CYRA-1510).
    class Waiting
      def initialize(account:, organization:, projects:)
        @account = account
        @organization = organization
        @projects = projects
      end

      def count = proposed.count + asked.count

      def goals
        proposed.preload(tasks: [ :team, :project, :blockers, :ticket, :puck, :parent, { attempts: :puck, events: :puck } ]).order(:created_at, :id).to_a
      end

      def tasks
        asked.preload(:team, :goal, :puck, :attempts, ticket: :project).order(:updated_at, :id).to_a
      end

      private

      # A goal that touches a project the person can no longer open stays out, like its tasks.
      def proposed
        Goal.where(account_id: @account.id, organization_id: @organization.id, status: "proposed")
            .where.not(id: Task.where.not(project_id: @projects.select(:id)).select(:goal_id))
      end

      def asked
        Task.joins(:goal).where(account_id: @account.id, organization_id: @organization.id, project_id: @projects.select(:id))
            .where(waits_for: "owner", status: %w[blocked delivered], coworkers_goals: { account_id: @account.id, status: "approved" })
            .where.not(id: Task.where.not(parent_id: nil).select(:parent_id))
      end
    end
  end
end
