# frozen_string_literal: true

module Coworkers
  module Goals
    # The person's single decision. Approving turns every task into a ticket reserved for the Puckies.
    class Decide < ApplicationService
      def initialize(account:, organization:, goal_id:, approve:)
        @account = account
        @organization = organization
        @goal_id = goal_id
        @approve = approve
      end

      def self.manager?(account, organization)
        Connections::CoworkerMembership.internal(organization).exists?(account_id: account.id) &&
          Authorization::Resolver.new(account:, organization:).can?("organization.manage")
      end

      def call
        Goal.transaction(requires_new: true) do
          raise ActiveRecord::RecordNotFound unless @account&.human? && self.class.manager?(@account, @organization)

          goal = Goal.where(organization: @organization, account: @account).lock.find(@goal_id)
          wanted = @approve ? "approved" : "declined"
          next goal.status == wanted ? Result.ok(goal) : conflict unless goal.proposed?

          goal.update!(status: wanted, decided_at: Time.current)
          @approve ? open_tasks(goal) : goal.tasks.update_all(status: "cancelled", updated_at: Time.current)
          Result.ok(goal)
        end
      rescue ActiveRecord::RecordNotFound
        Result.err(AppError.new("Goal unavailable", code: "R404-COWORKERS-062", status: :not_found))
      end

      private

      # A project taken from a team between the proposal and the approval stops the whole approval.
      def open_tasks(goal)
        tasks = goal.tasks.to_a
        pairs = Connections::CoworkerProject.where(team_id: tasks.map(&:team_id)).pluck(:team_id, :project_id)
        raise ActiveRecord::RecordNotFound unless tasks.all? { |task| pairs.include?([ task.team_id, task.project_id ]) }

        tasks.each { |task| Open.call(task:, goal:, account: @account, organization: @organization) }
        Rounds.call(goal:)
      end

      def conflict
        Result.err(AppError.new("Goal already decided", code: "R409-COWORKERS-062", status: :conflict))
      end
    end
  end
end
