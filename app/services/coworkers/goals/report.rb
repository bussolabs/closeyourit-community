# frozen_string_literal: true

module Coworkers
  module Goals
    # How one try ends. Whoever fails or disappears is called back once, then somebody else decides.
    class Report < ApplicationService
      OUTCOMES = %w[delivered blocked failed].freeze
      NOTE = 1..2_000
      SPARE = 1

      # Paths the Mac may name: the task's folder, or the project's own tests.
      Reach = Data.define(:folder) do
        def include?(path) = Task.folder?(path) && (path.start_with?("#{folder}/") || path.match?(%r{\A(?:test|tests|spec)/}))
      end

      def self.lose(task, attempt)
        attempt&.update!(status: "lost", finished_at: Time.current)
        new(task:, attempt:, outcome: "failed", note: nil).send(:step_back)
      end

      def initialize(task:, attempt:, outcome:, note:, evidence: nil)
        @task = task
        @attempt = attempt
        @outcome = outcome
        @note = note
        @evidence = evidence
      end

      def call
        return invalid unless OUTCOMES.include?(@outcome) && @note.is_a?(String) && NOTE.cover?(@note.strip.length) && !@note.include?("\0")
        return invalid if @outcome == "delivered" ? !proven? : !@evidence.nil?

        @attempt.update!(status: @outcome, note: @note.strip, evidence: @evidence, finished_at: Time.current)
        case @outcome
        when "delivered" then move("delivered", waits_for: "lead")
        when "blocked" then move("blocked", waits_for: "lead")
        else step_back
        end
        Result.ok(@task)
      end

      private

      def proven?
        FileProof.build_from(@evidence, writes: Reach.new(@task.folder), outcome: "passed").present?
      end

      def step_back
        asked = @task.events.reload.select { |event| %w[assigned resumed reopened].include?(event.kind) }.map(&:created_at).max || @task.created_at
        tries = @task.attempts.reload.count { |item| %w[failed lost].include?(item.status) && item.created_at >= asked }
        tries <= SPARE ? move("open", waits_for: nil) : move("blocked", waits_for: "lead")
      end

      def move(status, waits_for:)
        @task.update!(status:, waits_for:)
        ticket = Ticketing::Ticket.find(@task.ticket_id)
        ticket.update!(execution_claim_id: nil, execution_claim_until: nil) if ticket.execution_claim_id
      end

      def invalid
        Result.err(AppError.new("Invalid task report", code: "R422-COWORKERS-064"))
      end
    end
  end
end
