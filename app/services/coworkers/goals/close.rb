# frozen_string_literal: true

module Coworkers
  module Goals
    # Closes the ticket of a finished or cancelled task. The order between tasks was already respected by the tasks.
    class Close < ApplicationService
      def initialize(task:, account:)
        @task = task
        @account = account
      end

      def call
        ticket = @task.ticket
        organization = ticket.project.organization
        status = organization.ticket_statuses.active.category_done.ordered.first
        return Result.ok(@task) unless status

        # A cancelled task can end before the ones it waits for, and the prerequisite gate would refuse it.
        release(ticket) if @task.status == "cancelled"
        Ticketing::ChangeStatus.call(organization:, ticket:, status_id: status.id, channel: :workflow, actor: @account)
      end

      private

      def release(ticket)
        ticket.dependencies.ids.each { |id| Ticketing::RemoveDependency.call(ticket:, dependency_id: id, actor: @account, true_actor: @account) }
      end
    end
  end
end
