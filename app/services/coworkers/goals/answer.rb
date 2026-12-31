# frozen_string_literal: true

module Coworkers
  module Goals
    # The person's word on a task nobody else could move: accept what was delivered, go on with this note, or drop it.
    class Answer < ApplicationService
      WAITING = { "accept" => %w[delivered], "resume" => %w[delivered blocked], "drop" => %w[delivered blocked] }.freeze

      def initialize(account:, organization:, task_id:, decision:, note: nil)
        @account = account
        @organization = organization
        @task_id = task_id
        @decision = decision
        @note = note.to_s.strip
      end

      def call
        Task.transaction(requires_new: true) do
          raise ActiveRecord::RecordNotFound unless @account&.human? && Decide.manager?(@account, @organization)

          found = Task.where(organization_id: @organization.id, account_id: @account.id).find(@task_id)
          goal = Goal.lock.find(found.goal_id)
          task = Task.lock.find(found.id)
          next conflict unless goal.approved? && task.waits_for == "owner" && WAITING[@decision]&.include?(task.status)
          next conflict if @decision == "resume" && !@note.length.between?(1, 1_000)

          @decision == "resume" ? resume(task) : close(task)
          Rounds.call(goal:)
          Result.ok(task)
        end
      rescue ActiveRecord::RecordNotFound
        Result.err(AppError.new("Task unavailable", code: "R404-COWORKERS-065", status: :not_found))
      end

      private

      def resume(task)
        task.update!(status: "open", waits_for: nil)
        task.events.create!(kind: "reopened", note: @note)
      end

      def close(task)
        task.update!(status: @decision == "accept" ? "done" : "cancelled", waits_for: nil)
        task.events.create!(kind: @decision == "accept" ? "accepted" : "cancelled", note: @note.presence)
        Close.call(task:, account: @account)
      end

      def conflict
        Result.err(AppError.new("Task already decided", code: "R409-COWORKERS-065", status: :conflict))
      end
    end
  end
end
