# frozen_string_literal: true

module Agents
  module Staging
    # CYRA-1427 — which version staging really held since the delivery, rebuilt from scratch at every check.
    #
    # The trial releases are the finished CI jobs the webhook saves (Github::CiJobRun): one run attempt whose
    # deploy and smoke steps both succeeded is a release of its commit, finished when the later step finished.
    # Before reading them, the runs GitHub never announced are read from GitHub and saved like the webhook would
    # (DeployHistory#recover), so a lost delivery leaves no hole.
    #
    # Ordered by finish time, every release is asked whether its commit contains the work: the wait starts at
    # the first release of the most recent unbroken stretch that holds it. A release that keeps the work does
    # not reset that start; one without it ends the stretch. Nothing is stored about how far the reading got:
    # an old delivery that arrives late changes the answer at the next check, whatever the order it came in.
    class DeployHistory
      STEPS = DeployRun::STEPS
      SUCCESS = DeployRun::SUCCESS
      FAILED_CONCLUSIONS = DeployRun::FAILED_CONCLUSIONS
      # The release of the delivered tag starts, and may end, before the delivery is reported: history is read
      # from a little before it. A release without the work there only ends a stretch that never began.
      LOOKBACK = 2.hours
      # R-1 — how many runs never announced are read in detail in one check; the rest wait for the next one.
      RECOVERY_LIMIT = 10
      # The containment of two commits never changes: the answer is kept.
      CONTAINS_TTL = 30.days

      Release = Data.define(:run_id, :run_attempt, :commit, :finished_at)
      # `start`: the beginning of the latest stretch with the work, or nil. `first_held_at`: the first release
      # that ever held it (nil when none did). `failed`: a release of the declared commit went wrong.
      # `complete`: every run GitHub knows was read; only then the check counts as a full one.
      # `replaced_by`: the run that ended the latest stretch with the work, while none started after it (CYRA-1453).
      Reading = Data.define(:start, :first_held_at, :failed, :complete, :replaced_by) do
        def held? = !first_held_at.nil?

        def interrupted? = held? && start.nil?
      end

      def self.step?(job_name) = STEPS.include?(name_tail(job_name))

      def self.name_tail(name) = name.to_s.split("/").last.to_s.strip

      def self.read(...) = new(...).read

      def initialize(client:, repository:, commit:, since:)
        @client = client
        @repository = repository
        @commit = commit
        @since = since
        @contains = {}
      end

      # Raises Github::Client::Error when GitHub cannot be read: no history is then better than half of one.
      def read
        complete = recover
        start = nil
        first_held_at = nil
        replaced_by = nil
        releases.each do |release|
          if contains_work?(release.commit)
            start ||= release.finished_at
            first_held_at ||= release.finished_at
          else
            replaced_by = "#{release.run_id}-#{release.run_attempt}" if start
            start = nil
          end
        end
        Reading.new(start:, first_held_at:, failed: failed? && first_held_at.nil?, complete:,
                    replaced_by: (replaced_by if start.nil?))
      end

      # Every trial release finished since a little before the delivery (LOOKBACK: the release of the delivered
      # tag may end before the delivery is reported), oldest first. A delivery GitHub repeated is one row.
      def releases
        @releases ||= attempts.filter_map do |(run_id, run_attempt), jobs|
          green = STEPS.map { |step| jobs.find { |job| self.class.name_tail(job.job_name) == step && job.conclusion == SUCCESS } }
          next unless green.all? && green.map(&:head_sha).uniq.one?

          Release.new(run_id:, run_attempt:, commit: green.first.head_sha, finished_at: green.map(&:completed_at).max)
        end.sort_by { |release| [ release.finished_at, release.run_id, release.run_attempt ] }
      end

      # R-5 — GitHub that no longer knows one of the two commits counts as a release without the work.
      def contains_work?(release_commit)
        return true if release_commit == @commit

        @contains.fetch(release_commit) do
          @contains[release_commit] = Rails.cache.fetch(contains_key(release_commit), expires_in: CONTAINS_TTL) do
            @client.commit_contained?(@repository.github_installation_id, @repository.full_name, release_commit, @commit)
          end
        rescue Github::Client::Error => e
          raise if e.transient?

          @contains[release_commit] = false
        end
      end

      private

      # The step jobs of this repository, grouped by run attempt.
      def attempts
        @attempts ||= Github::CiJobRun.joins(:ci_job)
                        .where(github_ci_jobs: { repository_id: @repository.id })
                        .where(completed_at: (@since - LOOKBACK)..)
                        .where(step_names_sql)
                        .select("github_ci_job_runs.*, github_ci_jobs.job_name AS job_name")
                        .to_a
                        .select { |job| self.class.step?(job.job_name) }
                        .group_by { |job| [ job.run_id, job.run_attempt ] }
      end

      def step_names_sql
        clauses = STEPS.map { |step| ActiveRecord::Base.sanitize_sql_array([ "github_ci_jobs.job_name LIKE ?", "%#{step}" ]) }
        "(#{clauses.join(' OR ')})"
      end

      # A trial release of the declared commit went wrong. It only matters while none ever held the work.
      def failed?
        attempts.values.any? do |jobs|
          jobs.any? { |job| job.head_sha == @commit && FAILED_CONCLUSIONS.include?(job.conclusion) }
        end
      end

      def contains_key(release_commit) = "staging:contains:#{@repository.id}:#{release_commit}:#{@commit}"

      # WI-3 — the finished runs since the delivery that left no saved job are read from GitHub and saved.
      # True when nothing is left unread.
      def recover
        listing = @client.repository_workflow_runs(@repository.github_installation_id, @repository.full_name,
                                                   created_since: @since - LOOKBACK)
        runs = listing[:runs].select { |run| run.is_a?(Hash) && run["id"].present? }
        missing = runs.reject { |run| saved?(run) || recovered?(run) }
        missing.first(RECOVERY_LIMIT).each { |run| recover_run(run) }
        listing[:complete] && missing.size <= RECOVERY_LIMIT
      end

      def saved?(run)
        saved_attempts.include?([ run["id"].to_i, (run["run_attempt"] || 1).to_i ])
      end

      # A test job or a lone deploy webhook cannot prove the staging history is complete.
      def saved_attempts
        @saved_attempts ||= Github::CiJobRun.joins(:ci_job)
                                            .where(github_ci_jobs: { repository_id: @repository.id })
                                            .where(completed_at: (@since - LOOKBACK)..)
                                            .where(step_names_sql)
                                            .pluck(:run_id, :run_attempt, "github_ci_jobs.job_name")
                                            .group_by { |id, attempt, _| [ id, attempt ] }
                                            .select { |_, rows| (STEPS - rows.map { |row| self.class.name_tail(row.last) }).empty? }
                                            .keys.to_set
      end

      # A run whose jobs were all skipped saves nothing: it is remembered as read, not read again every check.
      def recovered?(run) = Rails.cache.exist?(recovered_key(run))

      def recovered_key(run) = "staging:recovered_run:#{@repository.id}:#{run['id']}:#{run['run_attempt'] || 1}"

      def recover_run(run)
        jobs = @client.workflow_run_jobs(@repository.github_installation_id, @repository.full_name, run["id"], filter: "all")
        jobs.each { |job| Github::RecordCiJobRun.call(repository: @repository, job:) if job.is_a?(Hash) }
        Rails.cache.write(recovered_key(run), true, expires_in: 1.day)
      end
    end
  end
end
