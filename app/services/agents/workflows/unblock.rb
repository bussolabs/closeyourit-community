# frozen_string_literal: true

module Agents
  module Workflows
    # Rimette in coda una lavorazione fermata dal tetto ai tentativi di revisione (CYRA-218).
    #
    # Serve perché il blocco scatta proprio dove NON c'è ancora niente da approvare: una fase bocciata non
    # produce effetti, quindi un planner bocciato due volte non ha creato nessun Agents::Plan e sia
    # ApprovePlan sia RequestPlanChanges falliscono con `stale` (cercano l'ultima versione del piano, che
    # non esiste). Senza questa via d'uscita l'unica azione possibile su una lavorazione ferma sarebbe
    # annullarla — buttando via anche il triage già fatto.
    #
    # Decide il CTO effettivo, come per il piano: è la stessa decisione ("questa lavorazione va avanti"),
    # presa un passo prima.
    #
    # CYRA-267: rimette in coda per davvero. Azzerare blocked_at basta solo se la fase bocciata è il planner
    # (l'unica senza un avvio proprio); per tutte le altre il claim ha già scritto <fase>_started_at e la
    # coda continuerebbe a saltarle — il pulsante sembrava funzionare e la lavorazione restava ferma.
    class Unblock < ApplicationService
      include CtoGate
      include ConcludedTicketGate

      # Stops only a person lifts: the supporter's retry never does (CYRA-1197, CYRA-1278).
      PERSON_ONLY_KINDS = [ SafetyStop::KIND, RequestProductionApproval::KIND ].freeze

      # CYRA-1197 — `by_supporter:` is the supporter's retry, decided by Agents::Supporters::JudgeConsult under
      # the server's own checks: it skips the CTO gate, and it can never release a safety stop.
      def initialize(workflow:, actor:, by_supporter: false)
        @workflow = workflow
        @actor = actor
        @by_supporter = by_supporter
      end

      def call
        return forbidden unless @by_supporter || authorized_cto?
        return concluded_ticket if concluded_ticket?

        ApplicationRecord.transaction do
          @workflow.lock!
          return terminal if @workflow.terminal?
          return safety_stopped if @by_supporter && PERSON_ONLY_KINDS.include?(@workflow.blocked_kind)

          # CYRA-598 — quando a fermare è stata la macchina, la fase da riaprire è quella SCRITTA NEL
          # BLOCCO, non quella dedotta dagli attempt. La regola sta su Agents::Workflow
          # (#stopped_execution_phase) perché la legge anche #reassessable?: due copie divergono.
          stalled = @workflow.stopped_execution_phase
          rearm = @workflow.blocked_kind == "candidate_check" && !staging_stop?
          go_ahead = @workflow.blocked_kind == RequestProductionApproval::KIND
          @left_review = StatusProjection::GO_AHEAD_KINDS.include?(@workflow.blocked_kind)
          recheck_staging = staging_stop?
          retry_deploy = gated_deploy_stop?
          # CYRA-1367 — a release stop looks at the release again, for a full hour: a rerun on GitHub can close it.
          recheck_release = @workflow.blocked_kind == "release_probe"
          # Non è un errore sbloccare ciò che non è bloccato: due click ravvicinati sono la stessa
          # decisione presa una volta, non un conflitto da mostrare a chi l'ha presa.
          # CYRA-1197 — a person releasing a safety stop is the one way out of it.
          @workflow.safety_release = !@by_supporter
          record_person_retry!
          @workflow.update!(**Agents::Workflow.cleared_block) if @workflow.blocked_at?
          # Togliere il blocco NON rimette in coda niente (CYRA-267): la fase bocciata era stata claimata e
          # il suo <fase>_started_at è ancora scritto, quindi la coda continua a saltarla. Va riaperta come
          # fa il recovery degli orfani — è la stessa fase interrotta, con un'altra causa.
          @workflow.reload if stalled && @workflow.reopen_execution_phase!(stalled)
          rearm_candidate! if rearm
          rearm_staging!(retry_deploy) if recheck_staging
          @workflow.probes.live.find_each(&:rearm!) if recheck_release
          settle_production_approval(go_ahead)
        end
        # CYRA-1375 — once a person said yes, production is the machine's again: the ticket leaves review.
        StatusProjection.call(workflow: @workflow, actor: @actor) if @left_review
        Result.ok(@workflow)
      end

      private

      # A person's retry leaves a line in the ticket history, like every other decision on it.
      def record_person_retry!
        return if @by_supporter || !@workflow.blocked_at?

        Ticketing::RecordActivity.call(ticket: @workflow.ticket, action: "workflow_unblocked", actor: @actor,
                                       data: { phase: @workflow.blocked_phase, kind: @workflow.blocked_kind })
      end

      # CYRA-1366 — a trial release stopped before the staging check is looked at again (a tag sent again).
      # CYRA-1388 — the staging check stops with `candidate_check` too: on closer_staging it is the staging
      # check that looks again, never the delivery proposal.
      def staging_stop?
        return true if @workflow.blocked_phase == "closer_production" && gated_deploy_stop?

        @workflow.blocked_phase == "closer_staging" &&
          [ Staging::VerifyMerge::DEPLOY_STOP_KIND, "candidate_check" ].include?(@workflow.blocked_kind)
      end

      # A retry starts a fresh window without changing the delivery or attesting a release. CYRA-1424
      def rearm_staging!(retry_deploy)
        now = Time.current
        @workflow.assign_attributes(staging_deploy_retried_at: now, closer_staging_last_error_code: nil) if retry_deploy
        @workflow.update!(closer_staging_next_check_at: now)
      end

      def gated_deploy_stop?
        @workflow.blocked_kind == Staging::VerifyMerge::DEPLOY_STOP_KIND &&
          ProductionHold.deploy_gated?(@workflow.ticket.project)
      end

      # CYRA-1278 — lifting the wait for production IS the go-ahead: who and when stay on the workflow.
      # Lifting any other stop asks for it again while it is still owed.
      def settle_production_approval(go_ahead)
        return RequestProductionApproval.call(workflow: @workflow) unless go_ahead

        @workflow.update!(closer_production_approved_by: @actor, closer_production_approved_at: Time.current)
      end

      # CYRA-761 — un blocco del controllo della proposta lascia il candidato «rifiutato», che non è
      # fra gli stati ritentabili e non ha un prossimo controllo: togliere il cartello senza riarmarlo
      # vuol dire una scheda che dice «va avanti da sola» mentre nessuno torna a guardare.
      #
      # Una riga già verificata è la prova di cosa è stato approvato e non si riscrive: in quel caso
      # se ne apre una nuova sulla stessa proposta (senza `head_sha`, come alla consegna), e sarà il
      # prossimo giro a congelarle il codice letto.
      def rearm_candidate!
        latest = @workflow.delivery_candidates.order(:created_at).last
        return if latest.nil?

        row = @workflow.delivery_candidates.find_or_create_by!(
          repository_full_name: latest.repository_full_name, number: latest.number, head_sha: nil
        ) do |candidate|
          candidate.attempt = latest.attempt
          candidate.repository = latest.repository
        end
        row.update!(state: :pending, next_check_at: Time.current, last_error_code: nil,
                     repository: row.repository || linked_repository(row.repository_full_name))
      end

      # Un candidato rifiutato per `repository_not_linked` non ha un repository: se nel frattempo
      # qualcuno l'ha collegato, riarmarlo senza risolverlo lo farebbe rifiutare di nuovo per lo
      # stesso motivo. Stessa risoluzione della consegna (Agents::Attempts::Deliver).
      def linked_repository(full_name)
        Github::Repository.joins(project: :organization)
                          .find_by(full_name:, projects: { organization_id: @workflow.organization.id })
      end

      def safety_stopped
        Result.err(AppError.new("Safety stop: only a person can release this workflow",
                                code: "R409-WORKFLOW-018", status: :conflict))
      end

      def terminal
        Result.err(AppError.new("La lavorazione è chiusa e non può ripartire",
                                code: "R409-WORKFLOW-001", status: :conflict))
      end
    end
  end
end
