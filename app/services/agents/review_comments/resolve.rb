# frozen_string_literal: true

module Agents
  module ReviewComments
    # CYRA-1136 — resolves on GitHub the review threads an accepted autopilot delivery addressed. Only the
    # threads that attempt received: the others stay open. Each row keeps its own outcome; a thread GitHub
    # says is gone keeps the code and is not tried again, a broken channel is raised so the job retries.
    class Resolve < ApplicationService
      # The broken-channel code of Github::Client: a row that failed with it is tried again.
      RETRYABLE_CODE = "R502-GITHUB-001"

      def initialize(attempt_id:, client: ::Github::Client.new)
        @attempt_id = attempt_id
        @client = client
      end

      def call
        rows = Agents::ReviewComment.unresolved.includes(workflow: { ticket: :project })
                                    .where(attempt_id: @attempt_id, resolve_error_code: [ nil, RETRYABLE_CODE ]).to_a
        return Result.ok(0) if rows.empty?

        repository = rows.first.workflow.project.github_repository
        return Result.ok(0) if repository.nil?

        transient = nil
        resolved = rows.count do |row|
          resolve(repository, row)
        rescue ::Github::Client::Error => e
          row.update!(resolve_error_code: e.code)
          transient ||= e if e.transient?
          false
        end
        raise transient if transient

        Result.ok(resolved)
      end

      private

      def resolve(repository, row)
        return false unless repository.full_name == row.repository_full_name
        unless @client.resolve_review_thread(repository.github_installation_id, row.thread_id)
          raise ::Github::Client::Error.new("Thread resolution was not confirmed", code: RETRYABLE_CODE)
        end
        row.update!(resolved_at: Time.current, resolve_error_code: nil)
      end
    end
  end
end
