# frozen_string_literal: true

module Agents
  module Staging
    # After merge verification, a configured staging channel needs a timed release within 90 minutes.
    # Without a channel only an observed failure stops production. CYRA-1424
    class WatchDeploy < ApplicationService
      FAILED_CODE = "staging_run_failed"
      MISSING_CODE = "staging_not_deployed"
      UNREADABLE_CODE = "staging_deploy_unreadable"
      # CYRA-1424 — GitHub says the release went through but not when: the wait cannot start from a guess.
      UNTIMED_CODE = VerifyMerge::UNTIMED_CODE

      def initialize(workflow:, client: nil, now: Time.current)
        @workflow = workflow
        @client = client
        @now = now
      end

      def call
        return Result.ok(@workflow) unless self.class.watching?(@workflow)

        @gated = Workflows::ProductionHold.deploy_gated?(@workflow.ticket.project)
        @completed = @workflow.closer_staging_completed_at
        @deadline = VerifyMerge.deploy_deadline(@workflow)
        @candidate_id = @workflow.review_candidate_id
        candidate = @workflow.review_candidate
        @declared = VerifyMerge.declared_commit(@workflow)
        return @gated ? not_arrived : stop_watching if @declared.blank? || !VerifyMerge.matching_repository?(@workflow, candidate)
        return stop_watching if overdue? && !@gated

        reading = DeployRun.read(client:, installation: candidate.repository.github_installation_id,
                                 repository: candidate.repository_full_name, commit: @declared)
        case reading.outcome
        when DeployRun::FAILED then block!(FAILED_CODE)
        when DeployRun::RELEASED then released(reading.released_at)
        else @gated ? not_arrived : check_again
        end
      rescue Github::Client::Error
        unreadable
      end

      # Verified and not yet in production: armed, or (CYRA-1424) still without the time of its trial release
      # where the wait counts from it. Past production, stopping it is no longer in time.
      def self.watching?(workflow)
        return false unless workflow.closer_staging_verified_at? && !workflow.blocked_at? && !workflow.terminal? &&
                            workflow.closer_production_started_at.nil? && workflow.closer_production_completed_at.nil?

        workflow.closer_staging_deployed_at.nil? &&
          (workflow.closer_staging_next_check_at? || Workflows::ProductionHold.deploy_gated?(workflow.ticket.project))
      end

      private

      def client = @client ||= Github::Client.new

      # The same window the rule-on check waits for: past it the run is not coming.
      def overdue? = @deadline <= @now

      # CYRA-1424 — with a staging channel only a release that went through within the window counts: one read
      # late but finished in time is recorded, one finished past the window stops the work. Without its time,
      # GitHub is asked again, as when it cannot be read: the time of the check is never taken in its place.
      def released(at)
        return released!(at) unless @gated
        return unproven(UNTIMED_CODE) if at.nil?
        return block!(VerifyMerge::LATE_CODE) if at > @deadline

        released!(at)
      end

      def check_again
        return stop_watching if overdue?

        look_again
      end

      # CYRA-1424 — with a staging channel production waits for the release: past the window the work stops.
      def not_arrived
        overdue? ? block!(MISSING_CODE) : look_again
      end

      # GitHub did not answer: look again. With a staging channel, past the window and after a second failed
      # read in a row, the work stops: one unread look never ends a wait that was never read.
      def unreadable
        return check_again unless @gated

        unproven(UNREADABLE_CODE)
      end

      # No usable answer (unreadable, or a release without its time): look again, and past the window stop at
      # the second one in a row.
      def unproven(code)
        return block!(code) if overdue? && VerifyMerge.previous_read_failed?(@workflow)

        look_again(code)
      end

      def look_again(code = nil)
        current! do
          @workflow.update!(closer_staging_next_check_at: @now + VerifyMerge::DEPLOY_RETRY_EVERY,
                            closer_staging_last_error_code: code)
        end
      end

      def stop_watching
        current! { @workflow.update!(closer_staging_next_check_at: nil) }
      end

      def released!(at)
        current! do
          @workflow.update!(closer_staging_next_check_at: nil, closer_staging_last_error_code: nil,
                            closer_staging_deployed_at: at)
          Workflows::RequestProductionApproval.call(workflow: @workflow) if @gated
        end
      end

      # A production claimed while GitHub was being read is no longer stopped from here.
      def block!(code)
        current! do
          @workflow.update!(closer_staging_next_check_at: nil, closer_staging_last_error_code: code)
          Agents::Workflows::BlockExhaustedPhase.call(
            workflow: @workflow, phase: "closer_production", source: "staging_proof", reason: code,
            kind: VerifyMerge::DEPLOY_STOP_KIND
          )
        end
      end

      # Every write after the read happens under the lock, and only while the work is still watched for the
      # commit that was read: if it went back to staging meanwhile, an answer about the old commit neither
      # records, nor re-arms, nor stops the new one.
      def current!
        @workflow.with_lock do
          next unless @workflow.closer_staging_completed_at == @completed && @workflow.review_candidate_id == @candidate_id
          next unless VerifyMerge.deploy_deadline(@workflow) == @deadline
          next unless self.class.watching?(@workflow) && VerifyMerge.declared_commit(@workflow) == @declared

          yield
        end
        Result.ok(@workflow)
      end
    end
  end
end
