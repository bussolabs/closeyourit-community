# frozen_string_literal: true

module Coworkers
  module Knowledge
    # What a Puck keeps from a task it delivered with passed tests: a note of its own, at once, and a rule for the
    # squad, which its lead reviews. A text that cannot be saved never costs the delivery.
    class Learn < ApplicationService
      NOTE = 500

      def initialize(attempt:, learned:)
        @attempt = attempt
        @task = attempt.task
        @learned = learned.is_a?(Hash) ? learned : {}
      end

      def call
        own(@learned["own"])
        rule(@learned["title"], @learned["rule"])
        Result.ok(@attempt)
      end

      private

      # A note the person removed is not learned again.
      def own(text)
        text = text.is_a?(String) ? text.strip : ""
        return unless text.present? && text.length <= NOTE && !text.include?("\0")

        notes = MemoryNote.where(puck_id: @attempt.puck_id)
        return if notes.exists?(body: text) || notes.exists?(task_attempt_id: @attempt.id)

        notes.create!(body: text, status: "active", task_attempt_id: @attempt.id, scope: { "project_ids" => [ @task.project_id ] })
      end

      def rule(title, body)
        return unless [ title, body ].all? { |text| text.is_a?(String) && text.present? }
        return if KnowledgeEntry.exists?(source_attempt_id: @attempt.id)

        Suggest.call(account: @task.goal.account, organization: @task.goal.organization, team_id: @task.team_id, project_id: @task.project_id,
                     title:, body:, source: "#{Ticketing::Ticket.find(@task.ticket_id).code} · #{@task.title}".first(240), attempt: @attempt)
      end
    end
  end
end
