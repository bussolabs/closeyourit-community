# frozen_string_literal: true

module Agents
  module Attempts
    module Effects
      class Autopilot < Base
        # `already-delivered` avanza come `delivered`: il lavoro È consegnato, solo da una sessione
        # precedente — il contratto lo lascia dire soltanto con la PR come prova. Trattarlo diversamente
        # lascerebbe il ticket in coda a ripetere all'infinito una lavorazione già compiuta, che è
        # esattamente ciò che accadeva quando l'agente, non avendo lo stato, usciva dallo schema.
        ADVANCING_STATES = %w[delivered already-delivered].freeze

        # CYRA-614 — la verifica parte subito DOPO il commit, non dentro la transazione: dentro
        # terrebbe righe bloccate per la durata di una chiamata a GitHub, ed è la ragione per cui il
        # confronto con lo stato vivo della proposta non sta in questo pezzo.
        def after_commit
          Agents::CandidateVerificationJob.perform_later(@candidate.id) if @candidate
          # CYAU-286 — successful work may teach something worth keeping: one proposal at most, decided by a person.
          Knowledge::ProposeFromAttemptJob.perform_later(attempt_id: attempt.id) if result_state.in?(ADVANCING_STATES)
        end

        private

        def apply!
          return replan_from_agent! if result_state == "blocked" && failure_category == "invalid_plan" && !replanned_before?
          return resolve_conflict! if result_state == "blocked" && failure_category == "merge_conflict" && workflow.conflict_resolution_requested_at.nil?
          return block_from_agent! if result_state == "blocked"
          return unless result_state.in?(ADVANCING_STATES)

          # CYRA-612 — la consegna fa UNA cosa: prende nota di dove sta la proposta e lo scrive in un
          # registro che resta. Non sposta più il lavoro e non chiede niente a nessuno.
          #
          # Prima il lavoro entrava nella pila delle decisioni nell'istante in cui la macchina diceva «ho
          # finito» — e lo dicevano in due, senza che nessuno dei due avesse guardato: la skill spostava
          # il ticket da sé, e poi questo servizio lo spostava di nuovo appena riceveva il rapporto.
          # Nessuno aveva aperto la proposta, letto il codice, guardato l'esito dei controlli. Chi
          # approvava si trovava davanti una cosa che il sistema non aveva mai visto.
          #
          # `autopilot_completed_at` RESTA, e non è una svista: è il marcatore di conclusione che
          # `reopen_execution_phase!` legge. Senza, un host morto a metà riapre l'autopilot e la macchina
          # apre una SECONDA proposta sullo stesso lavoro.
          record_delivery_candidate!
          # CYAU-329 — the ticket says what the Tester measured, whoever decides on the delivery afterwards.
          address_review_comments!
          Agents::Tester::DeliveryRecord.call(workflow:, block: payload["tester"])
          workflow.update!(autopilot_completed_at: Time.current, conflict_resolution_requested_at: nil)
        end

        # A previous delivery or a different pull request is not evidence that the agent
        # addressed the selection attached to this claim.
        def address_review_comments!
          return unless result_state == "delivered" && @candidate

          rows = workflow.review_comments.pending.where(received_by_id: attempt.id,
                                                         repository_full_name: @candidate.repository_full_name,
                                                         pull_number: @candidate.number)
          rows.each { |row| row.update!(attempt:, workflow:) }
        end

        # La riga del registro: `pending`, da ricontrollare subito. Niente `head_sha` né `base_ref` —
        # quelli si congelano leggendo la risposta di GitHub, che qui non si interroga.
        #
        # Idempotente sulla terna (lavorazione, progetto, numero): una seconda consegna della stessa
        # proposta non fa una seconda riga. L'indice unico la coprirebbe comunque (`nulls_not_distinct`
        # rende uguali due `head_sha` nulli), ma farlo esplicitamente evita che una consegna ripetuta
        # esca come errore di database invece che come la cosa innocua che è.
        def record_delivery_candidate!
          coordinate = PullRequestUrl.coordinates(payload.dig("result", "delivery", "prUrl")) or return

          repository = Github::Repository.joins(project: :organization)
                                         .find_by(full_name: coordinate[:full_name],
                                                  projects: { organization_id: workflow.organization.id })
          @candidate = Agents::DeliveryCandidate.find_or_create_by!(
            workflow:, repository_full_name: coordinate[:full_name], number: coordinate[:number], head_sha: nil
          ) do |candidate|
            candidate.attempt = attempt
            candidate.repository = repository
            candidate.state = :pending
            candidate.next_check_at = Time.current
          end
          Agents::PullRequestOperation.record!(@candidate)
          # CYRA-1074 — a rejected row of the same pull request is checked again, not reused as it was.
          return if @candidate.state.in?(Agents::DeliveryCandidate::RETRYABLE_STATES)

          @candidate.update!(attempt:, state: :pending, next_check_at: Time.current, last_error_code: nil)
        end

        def failure_category = @payload.dig("result", "failure", "category")

        # CYRA-1362 — one replan per work: a second plan the delivery rejects blocks with its reason, because
        # planning and delivery bounced twelve sessions on CYRA-1236 without writing a line.
        def replanned_before?
          workflow.attempts.where(phase: @attempt.phase).where.not(id: @attempt.id)
                  .where("result -> 'failure' ->> 'category' = ?", "invalid_plan").exists?
        end

        # CYAU-300 — a code conflict with main gets one resolution attempt before it waits for a person: the
        # autopilot goes back to the queue marked for it, and the claim gives it to Codex with Claude as reviewer.
        # A second conflict blocks as before; the resolved branch still goes to a person's review.
        def resolve_conflict!
          workflow.reopen_execution_phase!(@attempt.phase)
          workflow.update!(**Agents::Workflow.conflict_round, **Agents::Workflow.cleared_block)
        end

        # CYRA-1062 — the approved plan does not fit the code: rerunning it would fail the same way, and
        # an approved plan cannot be changed by hand. Planning starts again with the machine's reason as
        # the change request, and the new plan waits for a person's approval as usual.
        def replan_from_agent!
          plan = workflow.plans.reorder(version: :desc).first
          plan&.update!(change_request: @payload.dig("result", "failure", "summary").to_s.presence || "invalid_plan")
          workflow.reopen_execution_phase!(@attempt.phase)
          workflow.update!(planned_at: nil, approved_at: nil, approved_by: nil, **Agents::Workflow.cleared_block)
        end
      end
    end
  end
end
