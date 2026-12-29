# frozen_string_literal: true

module Ticketing
  # Respinge la review di un ticket: dal suo status review-gate lo riporta sul primo status
  # in_progress non-gate (per position), con motivo OBBLIGATORIO. In un colpo solo: evento
  # `review_rejected` (fatto + reason snapshottata per audit) e motivo pubblicato dove si legge —
  # commento in discussione se è un messaggio breve, versione del resoconto se è lungo (vedi
  # #publish_reason). Il ping dedicato all'assignee parte dal NotifyJob (vedi
  # Notifications::DispatchEvent). Result pattern, broadcast come ChangeStatus.
  class RejectReview < ApplicationService
    include StatusBroadcasts
    include ::Agents::Workflows::ConcludedTicketGate

    # `mode` distingue i due rifiuti possibili su una lavorazione automatica:
    #   :rework — rimandala al lavoro. Il motivo scritto qui resta sul ticket e l'agente lo legge al
    #             giro dopo (commento o resoconto, vedi #publish_reason); la fase torna in coda e la
    #             bocciatura conta nel budget, così due rifiuti di fila fermano comunque tutto.
    #             CYRA-1377 — dopo il sì il lavoro riparte dalla scrittura del codice e il sì si toglie
    #             (#rework_approved_work): il rifacimento torna davanti a una persona prima del rilascio.
    #   :hold  — mettila da parte per una persona. Il ticket torna in lavorazione ma nessuno lo
    #             ripropone alle macchine.
    # Default :hold, che è il comportamento storico: un canale che non conosce ancora questa scelta
    # (la CLI, un'integrazione) non deve far ripartire lavorazioni senza averlo chiesto.
    MODES = %i[rework hold].freeze

    def initialize(organization:, ticket:, reason:, actor: nil, true_actor: nil, mode: :hold, delivery_key: nil,
                   pending_selection: nil)
      @pending_selection = pending_selection
      @organization = organization
      @ticket = ticket
      # Fine-riga normalizzati QUI, una volta (CYRA-389): la textarea manda CRLF, il commento e il
      # resoconto misurano il testo con LF, e la scelta di dove finisce la motivazione dipende dalla
      # sua lunghezza. Misurare il testo grezzo e farlo validare normalizzato vuol dire instradare
      # verso il commento un testo che il commento poi rifiuta, un carattere per riga alla volta.
      @reason = LengthBudget.normalize_newlines(reason).strip
      @actor = actor
      @true_actor = true_actor
      @delivery_key = delivery_key
      @mode = MODES.include?(mode.to_s.to_sym) ? mode.to_s.to_sym : :hold
    end

    def call
      # CYRA-630 — la stessa guardia del gemello che approva: su un ticket concluso non si decide.
      # Qui il rifiuto arrivava già, ma per il motivo sbagliato — «non c'è uno status in cui
      # respingere» invece di «il ticket è chiuso» — e chi leggeva andava a cercare nel posto sbagliato.
      return concluded_ticket if concluded_ticket?

      # CYRA-1404 — a delivery set aside for a person has left the review status but still waits on a
      # decision: sending it back to the machine is the one rejection it can still take.
      set_aside = set_aside_delivery
      in_reach = @ticket.status&.review_gate? || stopped_before_staging?(@ticket.agent_workflow)
      return not_in_review unless set_aside || (@delivery_key.nil? && in_reach)
      if @reason.blank?
        return Result.err(AppError.new(I18n.t("member.tickets.errors.reason_required"), code: "R422-TICKET-007"))
      end
      # Il tetto è quello del resoconto, dove la motivazione lunga finisce (CYRA-389). Il guard sta
      # PRIMA della transazione, non dopo: oltre soglia chi respinge riceve l'errore con il testo
      # ancora nella casella, invece di un respingimento fatto e una motivazione perduta.
      if @reason.length > Constants::REVIEW_REASON_MAX_CHARS
        return Result.err(AppError.new(
                            I18n.t("member.tickets.errors.reason_too_long",
                                   count: Constants::REVIEW_REASON_MAX_CHARS, actual: @reason.length),
                            code: "R422-TICKET-018"
                          ))
      end

      target = target_status
      if target.nil?
        return Result.err(AppError.new(I18n.t("member.tickets.errors.no_target_status"), code: "R422-TICKET-008"))
      end

      reject_delivery(target, set_aside)
    end

    private

    def reject_delivery(target, set_aside)
      return work_moved if @pending_selection && set_aside
      return rework_set_aside_delivery(set_aside, target) if set_aside

      approved = approved_workflow if @mode == :rework
      return work_moved if @pending_selection && approved
      return rework_approved_work(approved, target) if approved

      reject_pending_work(target)
    end

    def reject_pending_work(target)
      from_status = @ticket.status
      event = nil
      workflow = @ticket.agent_workflow
      expected = workflow&.review_candidate_id
      ApplicationRecord.transaction do
        @ticket.lock!
        workflow&.lock!
        return concluded_ticket if concluded_ticket?
        return not_in_review unless @ticket.status&.review_gate?
        return work_moved if workflow&.review_candidate_id != expected || already_rejected?(workflow)

        return work_moved if @pending_selection && !@pending_selection.call(workflow)

        delivery = Agents::Workflows::RejectedDelivery.snapshot(workflow)
        @ticket.update!(status: target)
        requeued = requeue_agent_phase!(workflow) if @mode == :rework
        event = RecordActivity.call(ticket: @ticket, actor: @actor, true_actor: @true_actor,
                                    action: "review_rejected",
                                    data: { status: { from: from_status.label, to: target.label },
                                            reason: @reason, mode: @mode.to_s, **delivery })
        # CYRA-1135 — the notes leave with this rejection. A hold sends nothing to a machine: its notes wait.
        ReviewNote.mark_sent!(ticket: @ticket, event:) if requeued
      end
      after_rejection(event)
    end

    def already_rejected?(workflow)
      workflow&.candidate_verified_at? && workflow.phase == Agents::Workflows::RejectedDelivery::PHASE &&
        Agents::Workflows::RejectedDelivery.rejected?(workflow)
    end

    # Post-commit: notifiche (ping assignee + watcher), motivo pubblicato, board realtime.
    def after_rejection(event)
      Ticketing::NotifyJob.perform_later(event_id: event.id)
      publish_reason
      broadcast_status_change(ticket: @ticket)
      Result.ok(@ticket)
    end

    # CYRA-1377 — the work a person already approved. Sending back only the last phase left the yes
    # written: the redone code went straight to the release, and after staging the release started again
    # with nobody approving it. Before the yes nothing changes (#requeue_agent_phase!).
    def approved_workflow
      workflow = @ticket.agent_workflow
      workflow if workflow && !workflow.terminal? && workflow.autopilot_approved_at?
    end

    # CYRA-1473 — approved work stopped before its staging delivery has left the review status, and a retry
    # repeats the same stop: only a rework takes it, and the next delivery asks for a new approval.
    def stopped_before_staging?(workflow)
      @mode == :rework && workflow.present? && !workflow.terminal? && workflow.autopilot_approved_at? &&
        workflow.blocked_at? && workflow.blocked_phase == "closer_staging" && !workflow.closer_staging_completed_at?
    end

    # CYRA-1377 — approved work redone from the start: the yes, the staging delivery, its proof, the go-ahead
    # and the production numbers all go (Agents::Workflow.approved_work_rework, Agents::Releases::Rewind),
    # so the next delivery comes back to a person before any release. Code already merged stays on the main
    # line: the new delivery starts from there and fixes it on top.
    #
    # The tags are read before any lock, as in «Rimanda allo staging»; everything else is decided again
    # under the ticket's and the workflow's locks (the order of the queue's claim) and written in one
    # transaction: either the ticket, the workflow, the numbers and the probes all change, or none does.
    def rework_approved_work(workflow, target)
      return safety_stopped if workflow.blocked_kind == Agents::Workflows::SafetyStop::KIND
      return work_moved if release_running?(workflow)

      now = Time.current
      rewind = Agents::Releases::Rewind.new(workflow:, actor: @actor, now:, reason: "rejected_for_rework")
      return tags_unreadable(rewind) if staging_number?(workflow) && rewind.read_tags.nil?

      from_status = @ticket.status
      event = nil
      error = nil
      ApplicationRecord.transaction do
        @ticket.lock!
        workflow.lock!
        error = changed_meanwhile(workflow)
        raise ActiveRecord::Rollback if error

        delivery = Agents::Workflows::RejectedDelivery.snapshot(workflow)
        landed_at = (workflow.closer_staging_verified_at || now) if workflow.closer_staging_completed_at?
        workflow.update!(**Agents::Workflow.approved_work_rework(now))
        unless rewind.release_numbers!(landed_at)
          error = rewind.number_taken? ? number_taken : tags_unreadable(rewind)
          raise ActiveRecord::Rollback
        end

        rewind.close_live_probes!
        @ticket.update!(status: target)
        event = RecordActivity.call(ticket: @ticket, actor: @actor, true_actor: @true_actor,
                                    action: "review_rejected",
                                    data: { status: { from: from_status.label, to: target.label },
                                            reason: @reason, mode: @mode.to_s, approval_withdrawn: true, **delivery })
        ReviewNote.mark_sent!(ticket: @ticket, event:)
      end
      return error if error

      after_rejection(event)
    end

    # CYRA-1404 — delivered work a person set aside (CYRA-1308): the ticket is out of review, the workflow
    # still waits on the delivery. Only a rework applies: holding it again would change nothing.
    def set_aside_delivery
      return if @delivery_key.blank? || @mode != :rework || @ticket.status&.review_gate?

      workflow = @ticket.agent_workflow
      workflow if workflow&.phase == "awaiting_autopilot_approval"
    end

    # CYRA-1404 — the set-aside delivery goes back to the machine like a rejection in review. Decided again
    # under the ticket's and the workflow's locks: a second click finds the phase already back in the queue.
    def rework_set_aside_delivery(workflow, target)
      event = nil
      error = nil
      ApplicationRecord.transaction do
        @ticket.lock!
        workflow.lock!
        error = set_aside_changed_meanwhile(workflow)
        raise ActiveRecord::Rollback if error

        from_status = @ticket.status
        delivery = Agents::Workflows::RejectedDelivery.snapshot(workflow)
        workflow.update!(**Agents::Workflow.cleared_block)
        unless workflow.send_phase_back_to_work!("autopilot")
          error = work_moved
          raise ActiveRecord::Rollback
        end
        @ticket.update!(status: target)
        event = RecordActivity.call(ticket: @ticket, actor: @actor, true_actor: @true_actor,
                                    action: "review_rejected",
                                    data: { status: { from: from_status.label, to: target.label },
                                            reason: @reason, mode: @mode.to_s, **delivery })
        ReviewNote.mark_sent!(ticket: @ticket, event:)
      end
      return error if error

      after_rejection(event)
    end

    # `lock!` reloaded the ticket: a close that landed after the first look is seen here, and a concluded
    # ticket is never reopened by sending its work back to the machine (CYRA-630).
    def set_aside_changed_meanwhile(workflow)
      return concluded_ticket if concluded_ticket?
      return safety_stopped if workflow.blocked_kind == Agents::Workflows::SafetyStop::KIND
      return work_moved if workflow.ticket_id != @ticket.id || workflow.delivery_key != @delivery_key
      return work_moved if @ticket.status&.review_gate? || workflow.phase != "awaiting_autopilot_approval"
      return work_moved if already_rejected?(workflow)

      nil
    end

    # Read again under the locks: a second click, a claim or a stop that landed after the first look.
    def changed_meanwhile(workflow)
      return not_in_review unless @ticket.status&.review_gate? || stopped_before_staging?(workflow)
      return safety_stopped if workflow.blocked_kind == Agents::Workflows::SafetyStop::KIND
      return work_moved if workflow.terminal? || !workflow.autopilot_approved_at? || release_running?(workflow)

      nil
    end

    # A machine is releasing this work right now: clearing its phase under it would let its delivery
    # land on a workflow that no longer expects it.
    def release_running?(workflow)
      workflow.attempts.where(phase: %w[closer_staging closer_production])
              .where.not(status: Agents::Attempt::TERMINAL_STATUSES).exists?
    end

    def staging_number?(workflow)
      Agents::ReleaseAssignment.exists?(workflow:, execution_phase: "closer_staging")
    end

    def not_in_review
      Result.err(AppError.new(I18n.t("member.tickets.errors.not_in_review"), code: "R422-TICKET-006"))
    end

    # CYRA-1197 — only a person's Unblock lifts a safety stop: a rejection is not one, and redoing the work
    # would hand it back to the machine that was stopped.
    def safety_stopped
      Result.err(AppError.new("La lavorazione è ferma per sicurezza: prima va sbloccata da una persona",
                              code: "R409-WORKFLOW-020", status: :conflict))
    end

    def work_moved
      Result.err(AppError.new("Il rilascio è in corso o la lavorazione è cambiata nel frattempo: riprova",
                              code: "R409-WORKFLOW-021", status: :conflict))
    end

    def tags_unreadable(rewind)
      Result.err(AppError.new("Non è stato possibile leggere le versioni già uscite",
                              code: "R409-WORKFLOW-008", status: :conflict, details: { github: rewind.github_error }))
    end

    def number_taken
      Result.err(AppError.new("Il numero di versione è stato assegnato a un'altra lavorazione",
                              code: "R409-WORKFLOW-009", status: :conflict))
    end

    # Rimette la lavorazione automatica in coda sulla fase che è stata rifiutata.
    #
    # Quale fase: quella conclusa e in attesa di approvazione, cioè l'ULTIMA che il claim ha avviato e
    # per cui la coda non propone più nulla. `ready_execution_phase` a questo punto è nil proprio per
    # quel motivo, quindi la si cerca a ritroso fra le fasi eseguibili.
    #
    # Il budget riparte (`cleared_block`) perché il rifiuto è una persona che dice "rifallo": ripartire
    # con il conteggio già a uno concederebbe un solo tentativo invece dei due dichiarati. È la stessa
    # scrittura che fa Agents::Workflows::Unblock, e sta nella stessa transazione del cambio di stato:
    # o vale tutto, o niente. Vero quando la fase è davvero tornata in coda (CYRA-1135: le note partono solo allora).
    def requeue_agent_phase!(workflow)
      return false if workflow.nil? || workflow.terminal?

      phase = Agents::Workflow::PHASE_START_COLUMNS.keys.reverse.find do |candidate|
        columns = Agents::Workflow::PHASE_START_COLUMNS.fetch(candidate)
        workflow[columns[:started]].present?
      end
      return false if phase.nil?

      workflow.update!(**Agents::Workflow.cleared_block)
      workflow.send_phase_back_to_work!(phase)
    end

    # Destinazione risolta per semantica (category), MAI per code hardcoded: gli status sono
    # lookup per-org rinominabili. Primo attivo in_progress non review-gate per position.
    def target_status
      @organization.ticket_statuses.active.where(review_gate: false).category_in_progress.ordered.first
    end

    # Dove finisce il testo del respingimento, e perché in due posti diversi (CYRA-389).
    #
    # Un motivo BREVE è un messaggio: sta nella discussione, dove chi apre il ticket lo trova subito e
    # dove lo rilegge l'agente al giro dopo. Un motivo LUNGO nella discussione non ci sta — il tetto
    # del commento è 240 caratteri per scelta (Ticketing::Constants::COMMENT_MAX_CHARS) — e prima finiva in
    # un warn nei log: la motivazione restava solo nel jsonb dell'evento, che nessuna pagina mostra,
    # quindi il perché di un lavoro respinto usciva dal prodotto proprio quando era tutto il valore
    # del gesto. Va nel resoconto, che è il posto del testo lungo di questo ticket e si legge anche
    # dalla CLI; in discussione RecordReport lascia comunque la riga di servizio che dice dov'è.
    #
    # Post-commit e non bloccante in entrambi i rami: la reason è già snapshottata nell'evento
    # (audit), e un fallimento qui non deve annullare un respingimento ormai committato.
    def publish_reason
      result = publish_result
      return unless result.err?

      Rails.logger.warn("RejectReview: motivo non pubblicato (ticket=#{@ticket.id}, code=#{result.error.code})")
    end

    def publish_result
      if @reason.length > Ticketing::Constants::COMMENT_MAX_CHARS
        return RecordReport.call(ticket: @ticket, author: @actor, body: @reason, source: :review_rejection)
      end

      AddComment.call(ticket: @ticket, author: @actor, params: { body: @reason })
    end
  end
end
