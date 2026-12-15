# frozen_string_literal: true

module Agents
  module Staging
    # CYRA-1294 — whether the trial release of a commit really went through: the deploy to staging and its
    # smoke check, read from the jobs of the GitHub Actions runs on that commit. A green run is not enough:
    # a run whose two jobs were skipped stays green and released nothing.
    class DeployRun
      STEPS = %w[deploy-staging smoke-staging].freeze
      SUCCESS = "success"
      # Conclusions that say "it went wrong". `nil` is still running and is not one of them.
      FAILED_CONCLUSIONS = %w[failure cancelled timed_out startup_failure].freeze

      RELEASED = :released
      FAILED = :failed
      PENDING = :pending

      # CYRA-1424 — the outcome and, when released, when the two steps finished (nil if GitHub did not say).
      Reading = Data.define(:outcome, :released_at)
      Run = Data.define(:succeeded, :conclusion, :finished_at)

      def self.outcome(...) = new(...).outcome

      def self.read(...) = new(...).read

      def initialize(client:, installation:, repository:, commit:)
        @client = client
        @installation = installation
        @repository = repository
        @commit = commit
      end

      def outcome = read.outcome

      # A failed run only counts when no other run on the same commit released: a tag pushed again after a
      # cancelled run is a release that went fine. CYRA-1424 — with several releases, the first one counts.
      def read
        runs = release_runs
        released = runs.select(&:succeeded)
        return Reading.new(outcome: RELEASED, released_at: released.filter_map(&:finished_at).min) if released.any?
        return Reading.new(outcome: FAILED, released_at: nil) if runs.any? { |run| FAILED_CONCLUSIONS.include?(run.conclusion) }

        Reading.new(outcome: PENDING, released_at: nil)
      end

      private

      # Only the runs that hold the two jobs: the names come from a called workflow, so they carry its prefix.
      def release_runs
        @client.workflow_runs(@installation, @repository, @commit).flat_map do |run|
          next [] unless run["head_sha"] == @commit

          jobs = @client.workflow_run_jobs(@installation, @repository, run["id"], filter: "all")
          jobs.select { |job| STEPS.include?(name_tail(job["name"])) }
              .group_by { |job| job["run_attempt"] }.values.map { |attempt| assess(attempt, run) }
        end
      end

      def assess(jobs, run)
        green = STEPS.map do |step|
          jobs.find { |job| name_tail(job["name"]) == step && job["conclusion"] == SUCCESS }
        end
        failure = jobs.pluck("conclusion").find { |value| FAILED_CONCLUSIONS.include?(value) }
        Run.new(succeeded: green.all?, conclusion: failure || run["conclusion"],
                finished_at: (finished_at(green) if green.all?))
      end

      # The end of the release: the later of the two steps, the smoke check after the deploy.
      def finished_at(jobs)
        times = jobs.map { |job| Time.zone.rfc3339(job["completed_at"]) if job["completed_at"].present? }
        times.all? ? times.max : nil
      rescue ArgumentError
        nil
      end

      def name_tail(name) = name.to_s.split("/").last.to_s.strip
    end
  end
end
