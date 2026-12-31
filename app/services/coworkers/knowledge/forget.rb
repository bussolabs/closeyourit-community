# frozen_string_literal: true

module Coworkers
  module Knowledge
    # A person removes what a colleague kept for itself. Colleagues have no command for this.
    class Forget < Operation
      private

      def perform
        raise Denied unless @manager && uuid?(@options[:id])

        tasks = Task.where(account_id: @account.id, project_id: @links.keys).select(:id)
        note = MemoryNote.active.where(puck_id: @team.roles.select(:id), task_attempt_id: TaskAttempt.where(task_id: tasks).select(:id)).lock.find(@options[:id])
        note.update!(status: "dismissed")
        note
      end
    end
  end
end
