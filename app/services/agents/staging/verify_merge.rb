# frozen_string_literal: true

module Agents
  module Staging
    # CYRA-620 — la prova che il codice approvato è DAVVERO atterrato sulla linea principale.
    #
    # Finora il lavoro andava avanti perché la macchina scriveva «fatto». Se l'ultimo passaggio non
    # riusciva — spedizione rifiutata, connessione caduta, copia di lavoro vecchia — nessuno se ne
    # accorgeva: il passo dopo partiva lo stesso, e in produzione poteva uscire un codice diverso da
    # quello approvato, o nessuno.
    #
    # Due domande, e servono tutte e due:
    #   1. il commit che la macchina dichiara di aver preparato è dentro il ramo principale?
    #   2. quel commit contiene il codice che una persona ha approvato?
    #
    # La seconda non è una ripetizione della prima: senza, una macchina che lavora su una copia
    # vecchia può spingere qualcosa che atterra benissimo e non è ciò che hai guardato.
    class VerifyMerge < ApplicationService
      # Ogni quanto tornare a guardare, e per quanto insistere prima di chiamare una persona. Il
      # ritardo fra la spedizione e la sua visibilità si misura in secondi, non in minuti: oltre la
      # grazia non è più «non ancora», è «non è arrivato».
      RETRY_EVERY = 1.minute
      GRACE_WINDOW = 15.minutes
      # CYRA-1294 — the trial release runs the whole suite before it deploys: it is looked at less often, and
      # past this window from the delivery a person is called. CYRA-1475 — long enough for a run held in the queue:
      # a failed release stops at once anyway.
      DEPLOY_RETRY_EVERY = 3.minutes
      DEPLOY_GRACE_WINDOW = 4.hours
      # CYRA-1366 — a trial release that failed or never came is told as such, not as a proposal check.
      DEPLOY_STOP_KIND = "staging_deploy"
      LATE_CODE = "staging_deploy_late"
      # CYRA-1424 — the release went through but GitHub did not say when: asked again, never guessed.
      UNTIMED_CODE = "staging_deploy_untimed"

      DEPLOY_STOP_CODES = [ "staging_run_failed", "staging_not_deployed", "staging_deploy_unreadable", UNTIMED_CODE, LATE_CODE ].freeze

      def self.deploy_stop_key(workflow)
        return "late" if workflow.blocked_reason.to_s.end_with?(LATE_CODE)
        return "unreadable" if workflow.blocked_reason.to_s.end_with?("staging_deploy_unreadable", UNTIMED_CODE)

        workflow.blocked_reason.to_s.end_with?("staging_not_deployed") ? "missing" : "failed"
      end

      # The commit the closer declares it prepared. It sits in the attempt's result, an immutable audit:
      # it is never taken from the branch, which moves.
      def self.declared_commit(workflow)
        workflow.attempts.where(phase: "closer_staging", status: :approved)
                .where("result ->> 'state' = ?", "staging-released")
                .order(created_at: :desc)
                .pick(Arel.sql("result ->> 'commit'"))
      end

      def self.waiting_for_deploy?(workflow)
        workflow.closer_staging_last_error_code == "staging_run_pending" || previous_read_failed?(workflow)
      end

      def self.previous_read_failed?(workflow)
        %w[staging_deploy_unreadable staging_deploy_untimed].include?(workflow.closer_staging_last_error_code)
      end

      def self.deploy_deadline(workflow)
        (workflow.staging_deploy_retried_at || workflow.closer_staging_completed_at) + DEPLOY_GRACE_WINDOW
      end

      def self.matching_repository?(workflow, candidate)
        repo = candidate&.repository
        repo && repo.project_id == workflow.ticket.project_id && repo.full_name.casecmp?(candidate.repository_full_name) &&
          (repo.staging_channel? || !Workflows::ProductionHold.deploy_gated?(workflow.ticket.project))
      end

      def initialize(workflow:, client: nil, now: Time.current)
        @workflow = workflow
        @client = client
        @now = now
      end

      def call
        return Result.ok(@workflow) if @workflow.closer_staging_verified_at?
        return Result.ok(@workflow) unless @workflow.closer_staging_completed_at?

        return Result.ok(@workflow) if inactive?

        @completed = @workflow.closer_staging_completed_at
        @deadline = self.class.deploy_deadline(@workflow)
        @candidate_id = @workflow.review_candidate_id
        @declared = declared_commit
        already = AlreadyInProduction.declared(@workflow)
        return already_in_production(already) if already

        candidate = @workflow.review_candidate
        return escalate_to_human("staging_evidence_missing") if candidate.nil? || @declared.blank?

        landed?(candidate, @declared) ? after_merge(candidate, @declared) : not_yet(candidate)
      rescue Github::Client::Error => e
        e.transient? ? retry_later(e.code) : escalate_to_human("staging_unreadable")
      end

      private

      def inactive?
        @workflow.terminal? || @workflow.blocked_at? || @workflow.closer_production_started_at? ||
          @workflow.closer_production_completed_at?
      end

      # Recheck the delivery under lock after GitHub I/O, including negative and retry responses.
      def current!
        @workflow.with_lock do
          next if inactive? || @workflow.closer_staging_verified_at?
          next unless @workflow.closer_staging_completed_at == @completed && @workflow.review_candidate_id == @candidate_id
          next unless self.class.deploy_deadline(@workflow) == @deadline
          next unless declared_commit == @declared

          yield
        end
        Result.ok(@workflow)
      end

      def client = @client ||= Github::Client.new

      def declared_commit = self.class.declared_commit(@workflow)

      # CYRA-1379 — the step declared the work already shipped in a stable tag: closed when the tag holds the
      # approved commit, stopped with the reason otherwise. Unblocking sends it back to a normal trial release.
      def already_in_production(declared)
        check = AlreadyInProduction.new(workflow: @workflow, declared:, client:, now: @now)
        code = check.call
        return Result.ok(@workflow) if code.nil?
        return retry_later(code, every: DEPLOY_RETRY_EVERY) if code == AlreadyInProduction::DEPENDENCY_BLOCKED

        escalate_to_human(code, detail: "#{check.tag} (approved #{@workflow.review_candidate&.head_sha.to_s.first(12)})")
      end

      def landed?(candidate, declared)
        installation = candidate.repository&.github_installation_id
        return false if installation.blank?

        base = candidate.base_ref.presence || "main"
        client.commit_contained?(installation, candidate.repository_full_name, base, declared) &&
          client.commit_contained?(installation, candidate.repository_full_name, declared, candidate.head_sha)
      end

      # CYRA-1294 — where the project asks for it, the merge is not enough: the trial release must have gone
      # through. A failed one calls a person at once; one that never shows up, past the window.
      # CYRA-1366 — with the rule off the merge is enough, and the trial release is watched until production.
      # CYRA-1424 — with a staging channel the watch also records when it went through: the wait counts from there.
      def after_merge(candidate, declared)
        return verified!(watch_deploy: candidate.repository.present?) unless deploy_proof_required?(candidate)

        return escalate_to_human("staging_evidence_missing") unless self.class.matching_repository?(@workflow, candidate)

        reading = DeployRun.read(client:, installation: candidate.repository.github_installation_id,
                                 repository: candidate.repository_full_name, commit: declared)
        case reading.outcome
        when DeployRun::RELEASED then released(reading.released_at)
        when DeployRun::FAILED then escalate_to_human("staging_run_failed")
        else deploy_overdue? ? escalate_to_human("staging_not_deployed") : retry_later("staging_run_pending", every: DEPLOY_RETRY_EVERY)
        end
      rescue Github::Client::Error
        raise unless candidate.repository.staging_channel?

        unproven("staging_deploy_unreadable")
      end

      # CYRA-1424 — with a staging channel the wait counts from GitHub's time of the release, never the check's:
      # a release without its time is asked again (and past the window, at the second such answer, a person is
      # called); one that went through only past the window came too late. One read late but finished in time
      # counts. Without a staging channel the time does not start any wait, and the release is enough.
      def released(at)
        return verified!(deployed_at: at) unless Workflows::ProductionHold.deploy_gated?(@workflow.ticket.project)

        return unproven(UNTIMED_CODE) if at.nil?
        return escalate_to_human(LATE_CODE) if at > @deadline

        verified!(deployed_at: at)
      end

      def unproven(code)
        return escalate_to_human(code) if deploy_overdue? && self.class.previous_read_failed?(@workflow)

        retry_later(code, every: DEPLOY_RETRY_EVERY)
      end

      # CYRA-1366 — every piece of work goes to production (CYRA-1193), whatever its proof of done: all wait.
      def deploy_proof_required?(candidate)
        @workflow.ticket.project.staging_deploy_proof? && candidate.repository.present?
      end

      def deploy_overdue? = @deadline <= @now

      # `watch_deploy`: the next check belongs to Agents::Staging::WatchDeploy, until production starts.
      def verified!(watch_deploy: false, deployed_at: nil)
        current! do
          @workflow.update!(closer_staging_verified_at: @now, closer_staging_deployed_at: deployed_at,
                            closer_staging_last_error_code: nil,
                            closer_staging_next_check_at: (@now + DEPLOY_RETRY_EVERY if watch_deploy))
          # CYRA-1050 — a missing review status does not stop the release: the merge was seen anyway.
          # CYRA-1193 — production always follows, even when the merge is the proof of done: a beta tag
          # is not a release, and closing the work here left the stable release undone.
          Agents::Workflows::StatusProjection.call(workflow: @workflow)
          # CYRA-1278 — where the project asks for it, production now waits for a person.
          Agents::Workflows::RequestProductionApproval.call(workflow: @workflow)
        end
      end

      # «Non ancora» finché la finestra di grazia dalla consegna non è passata: fra la spedizione e la
      # sua visibilità passano secondi, e chiamare una persona in quei secondi la chiamerebbe per
      # niente. Oltre, non è più «non ancora».
      def not_yet(_candidate)
        return escalate_to_human("staging_not_merged") if past_grace?

        retry_later("not_merged_yet")
      end

      def past_grace?
        @workflow.closer_staging_completed_at < @now - GRACE_WINDOW
      end

      # Il servizio non risponde: si aspetta e si riprova da soli. Non si chiede niente a nessuno e la
      # lavorazione non risulta ferma — «non ho potuto guardare» non è «non è arrivato».
      def retry_later(code, every: RETRY_EVERY)
        current! do
          @workflow.update!(closer_staging_next_check_at: @now + every,
                            closer_staging_last_error_code: code,
                            closer_staging_checks_count: @workflow.closer_staging_checks_count + 1)
        end
      end

      def escalate_to_human(code, detail: nil)
        current! do
          @workflow.update!(closer_staging_next_check_at: nil, closer_staging_last_error_code: code)
          Agents::Workflows::BlockExhaustedPhase.call(
            workflow: @workflow, phase: "closer_staging", source: "staging_proof",
            reason: [ code, detail.presence ].compact.join(" on "),
            kind: DEPLOY_STOP_CODES.include?(code) ? DEPLOY_STOP_KIND : "candidate_check"
          )
        end
      end
    end
  end
end
