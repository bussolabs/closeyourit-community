# frozen_string_literal: true

module Agents
  module Staging
    # After merge verification, a configured staging channel needs a timed release within 90 minutes.
    # Without a channel only an observed failure stops production. CYRA-1424
    #
    # CYRA-1427 — with a staging channel the watch goes on until production starts: every check rebuilds from
    # scratch the history of the trial releases since the delivery (DeployHistory) and moves the start of the
    # wait to the latest unbroken stretch in which staging held the work, or clears it while staging does not.
    # A full check also stamps `staging_history_checked_at`: production needs one made after the wait ended.
    class WatchDeploy < ApplicationService
      FAILED_CODE = "staging_run_failed"
      MISSING_CODE = "staging_not_deployed"
      UNREADABLE_CODE = "staging_deploy_unreadable"
      # CYRA-1424 — GitHub says the release went through but not when: the wait cannot start from a guess.
      UNTIMED_CODE = VerifyMerge::UNTIMED_CODE
      # CYRA-1427 — staging held the work, then a release without it replaced it: the next one that holds it
      # starts the wait again, with no 90-minute stop.
      REPLACED_CODE = "staging_deploy_replaced"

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
        return watch_history(candidate.repository) if @gated
        return stop_watching if overdue?

        reading = DeployRun.read(client:, installation: candidate.repository.github_installation_id,
                                 repository: candidate.repository_full_name, commit: @declared)
        case reading.outcome
        when DeployRun::FAILED then block!(FAILED_CODE)
        when DeployRun::RELEASED then released!(reading.released_at)
        else check_again
        end
      rescue Github::Client::Error
        unreadable
      end

      # Verified and not yet in production. CYRA-1427 — with a staging channel always: staging can change until
      # production starts. Without one, only while armed and before its trial release was seen. Past production,
      # stopping it is no longer in time.
      def self.watching?(workflow)
        return false unless workflow.closer_staging_verified_at? && !workflow.blocked_at? && !workflow.terminal? &&
                            workflow.closer_production_started_at.nil? && workflow.closer_production_completed_at.nil?
        return true if Workflows::ProductionHold.deploy_gated?(workflow.ticket.project)

        workflow.closer_staging_deployed_at.nil? && workflow.closer_staging_next_check_at?
      end

      private

      def client = @client ||= Github::Client.new

      # The same window the rule-on check waits for: past it the run is not coming.
      def overdue? = @deadline <= @now

      # CYRA-1427 — the whole history, read again at every check. Only the first release that ever held the work
      # is held to the 90-minute window; after a replacement the next release that holds it is simply awaited.
      # A check that could not read every run GitHub knows is not a full one: it never stops the work and it
      # leaves production waiting for the next one.
      def watch_history(repository)
        history = DeployHistory.new(client:, repository:, commit: @declared, since: @completed)
        reading = history.read
        late = reading.held? && reading.first_held_at > @deadline && !held_before?
        stop = stop_code(reading, late)
        return block!(stop) if stop
        return look_again if late
        start = reading.start || (reading.first_held_at if no_wait?)
        return held!(reading, start) if start
        if reading.interrupted?
          replaced!(reading)
          return republish(repository, history, reading)
        end

        look_again(nil, checked: reading.complete)
      end

      # Only a full reading stops the work: a run left unread could be the release that is missing.
      def stop_code(reading, late)
        return unless reading.complete
        return FAILED_CODE if reading.failed
        return VerifyMerge::LATE_CODE if late

        MISSING_CODE if !reading.held? && overdue?
      end

      # CYRA-1450 — with no wait to serve, staging has nothing left to prove once it held the work.
      def no_wait?
        hold = Workflows::ProductionHold
        hold.run_window(@workflow, hold.window(@workflow.ticket.project)).zero?
      end

      # Staging already held the work once: the 90-minute window was met, whatever came after.
      def held_before?
        @workflow.closer_staging_deployed_at? || @workflow.closer_staging_last_error_code == REPLACED_CODE
      end

      def held!(reading, start)
        current! do
          first = @workflow.closer_staging_deployed_at.nil?
          @workflow.update!(closer_staging_deployed_at: start, closer_staging_last_error_code: nil,
                            closer_staging_next_check_at: @now + VerifyMerge::DEPLOY_RETRY_EVERY,
                            staging_history_checked_at: (@now if reading.complete))
          Workflows::RequestProductionApproval.call(workflow: @workflow) if first
        end
      end

      def replaced!(reading)
        current! do
          @workflow.update!(closer_staging_deployed_at: nil, closer_staging_last_error_code: REPLACED_CODE,
                            closer_staging_next_check_at: @now + VerifyMerge::DEPLOY_RETRY_EVERY,
                            staging_history_checked_at: (@now if reading.complete))
        end
      end

      # CYRA-1453 — a refusal of GitHub changes nothing here: the next check tries again.
      def republish(repository, history, reading)
        if reading.complete && @workflow.closer_staging_last_error_code == REPLACED_CODE
          Republish.call(repository:, client:, replaced_by: reading.replaced_by, contains: history.method(:contains_work?))
        end
        Result.ok(@workflow)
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
      # CYRA-1427 — once staging held the work, an unread look never stops it: the previous check no longer proves
      # continuity, and production waits for a new one once the wait is over.
      def unreadable
        return check_again unless @gated
        return look_again(@workflow.closer_staging_deployed_at? ? UNREADABLE_CODE : REPLACED_CODE) if held_before?

        unproven(UNREADABLE_CODE)
      end

      # No usable answer (unreadable, or a release without its time): look again, and past the window stop at
      # the second one in a row.
      def unproven(code)
        return block!(code) if overdue? && VerifyMerge.previous_read_failed?(@workflow)

        look_again(code)
      end

      # `checked`: this look rebuilt the whole history, and says so (CYRA-1427).
      def look_again(code = nil, checked: false)
        current! do
          changes = { closer_staging_next_check_at: @now + VerifyMerge::DEPLOY_RETRY_EVERY,
                      closer_staging_last_error_code: code }
          changes[:staging_history_checked_at] = @now if checked
          @workflow.update!(changes)
        end
      end

      def stop_watching
        current! { @workflow.update!(closer_staging_next_check_at: nil) }
      end

      # Without a staging channel the release is enough, and the watch ends.
      def released!(at)
        current! do
          @workflow.update!(closer_staging_next_check_at: nil, closer_staging_last_error_code: nil,
                            closer_staging_deployed_at: at)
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
