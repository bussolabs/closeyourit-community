# frozen_string_literal: true

module Coworkers
  module Goals
    # Called inside the transaction that approved the goal, or by a lead working within it.
    class Open < ApplicationService
      def initialize(task:, goal:, account:, organization:)
        @task = task
        @goal = goal
        @account = account
        @organization = organization
      end

      def call
        ticket = create_ticket
        # The goal is the approval behind the route. Every door of the automation refuses this destination.
        ticket.update!(execution_destination: "puckies", execution_version: 1, execution_proposal_id: @goal.id)
        @task.update!(ticket:, status: "open")
        blockers = Task.where(id: TaskLink.where(task_id: @task.id).select(:blocker_id)).where.not(ticket_id: nil)
        blockers.pluck(:ticket_id).each { |id| require_ticket(ticket, id) }
        Result.ok(@task)
      end

      private

      def create_ticket
        result = Ticketing::CreateTicket.call(
          organization: @organization, reporter: @account, true_actor: @account, origin: :assistant,
          params: { project_id: @task.project_id, title: @task.title, kind: :task, assignee_id: @account.id,
                    description: "#{@task.outcome}\n\n#{I18n.t('member.coworker_goals.ticket_origin', title: @goal.title)}",
                    status_id: Ticketing::FormOptions.default_status_id(@organization),
                    priority_id: Ticketing::FormOptions.default_priority_id(@organization) }
        )
        raise ActiveRecord::RecordNotFound if result.err?

        result.value
      end

      def require_ticket(ticket, blocker_id)
        visible = Authorization::VisibleScope.new(account: @account, organization: @organization).tickets
        result = Ticketing::AddDependency.call(ticket:, blocker_id:, visible_tickets: visible, actor: @account, true_actor: @account)
        raise ActiveRecord::RecordNotFound if result.err?
      end
    end
  end
end
