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
    include ConcludedGuard

    def initialize(organization:, ticket:, reason:, actor: nil, true_actor: nil)
      @organization = organization
      @ticket = ticket
      # Fine-riga normalizzati QUI, una volta (CYRA-389): la textarea manda CRLF, il commento e il
      # resoconto misurano il testo con LF, e la scelta di dove finisce la motivazione dipende dalla
      # sua lunghezza. Misurare il testo grezzo e farlo validare normalizzato vuol dire instradare
      # verso il commento un testo che il commento poi rifiuta, un carattere per riga alla volta.
      @reason = LengthBudget.normalize_newlines(reason).strip
      @actor = actor
      @true_actor = true_actor
    end

    def call
      return concluded_ticket if concluded_ticket?
      return not_in_review unless in_review?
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

      event = nil
      ApplicationRecord.transaction do
        # Read again under the lock: a decision or a closing that landed meanwhile wins.
        @ticket.lock!
        return concluded_ticket if concluded_ticket?
        return not_in_review unless in_review?

        from_status = @ticket.status
        @ticket.update!(status: target)
        event = RecordActivity.call(ticket: @ticket, actor: @actor, true_actor: @true_actor,
                                    action: "review_rejected",
                                    data: { status: { from: from_status.label, to: target.label }, reason: @reason })
      end

      # Post-commit: notifiche (ping assignee + watcher), motivo pubblicato, board realtime.
      Ticketing::NotifyJob.perform_later(event_id: event.id)
      publish_reason
      broadcast_status_change(ticket: @ticket)
      # A linked issue closes or reopens, and its board card moves (CYRA-1055).
      ::Github::Issues::Outbound.ticket_changed(@ticket)
      Result.ok(@ticket)
    end

    private

    def in_review? = @ticket.status&.review_gate?

    def not_in_review
      Result.err(AppError.new(I18n.t("member.tickets.errors.not_in_review"), code: "R422-TICKET-006"))
    end

    # Destinazione risolta per semantica (category), MAI per code hardcoded: gli status sono
    # lookup per-org rinominabili. Primo attivo in_progress non review-gate per position.
    def target_status
      @organization.ticket_statuses.active.where(review_gate: false).category_in_progress.ordered.first
    end

    # A short reason is a message and stays in the discussion. A long one does not fit there (the limit of a
    # comment is Constants::COMMENT_MAX_CHARS), so it goes to the report, the place for a ticket's long text:
    # RecordReport leaves in the discussion the line that says where it is. CYRA-389
    #
    # Post-commit e non bloccante in entrambi i rami: la reason è già snapshottata nell'evento
    # (audit), e un fallimento qui non deve annullare un respingimento ormai committato.
    def publish_reason
      result = publish_result
      return unless result.err?

      Rails.logger.warn("RejectReview: reason not published (ticket=#{@ticket.id}, code=#{result.error.code})")
    end

    def publish_result
      if @reason.length > Ticketing::Constants::COMMENT_MAX_CHARS
        return RecordReport.call(ticket: @ticket, author: @actor, body: @reason, source: :review_rejection)
      end

      AddComment.call(ticket: @ticket, author: @actor, params: { body: @reason })
    end
  end
end
