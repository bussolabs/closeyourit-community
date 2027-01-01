# frozen_string_literal: true

module Ticketing
  # Aggiunge un commento a un ticket già risolto e scoped dal controller (visibilità Fase E).
  # L'autore deve essere membro dell'org (validato sul model). Allegati opzionali. Result pattern.
  # `github:` carries the twin of a comment imported from GitHub (id, writer's login, cut?) and
  # `notify: false` keeps a bulk import quiet. A comment of a linked ticket is sent to its issue (CYRA-1055).
  class AddComment < ApplicationService
    GITHUB_ATTRIBUTES = %i[github_comment_id github_author_login github_truncated].freeze

    def initialize(ticket:, author:, params:, github: {}, notify: true)
      @ticket = ticket
      @author = author
      @params = params
      @github = github.to_h.symbolize_keys.slice(*GITHUB_ATTRIBUTES)
      @notify = notify
    end

    def call
      @ticket.with_lock { add_locked }
    end

    private

    def add_locked
      comment = @ticket.comments.new(body: @params[:body], author: @author, **@github)
      comment.files.attach(files) if files.present?
      if comment.save
        notify(comment) if @notify
        ActiveRecord.after_all_transactions_commit { Ticketing::BroadcastComment.call(comment:) }
        ::Github::Issues::Outbound.comment_added(comment)
        return Result.ok(comment)
      end

      too_long?(comment) ? too_long_error(comment) : invalid_error(comment)
    end

    private

    def too_long?(comment)
      comment.errors.details[:body].any? { |detail| detail[:error] == :length_budget_exceeded }
    end

    # Errore DEDICATO al superamento del tetto, e non il generico: è il messaggio che insegna il nuovo
    # posto del testo lungo a ogni chiamante esistente, umano o macchina. Un agente che prova a
    # postare 900 caratteri non deve leggere "commento non valido" ma "usa il resoconto".
    def too_long_error(comment)
      actual = comment.errors.details[:body].find { |d| d[:error] == :length_budget_exceeded }[:actual]
      Result.err(AppError.new(
                   I18n.t("member.tickets.comments.errors.too_long",
                          count: Ticketing::Constants::COMMENT_MAX_CHARS, actual: actual),
                   code: "R422-COMMENT-002", details: comment.errors.to_hash
                 ))
    end

    # Messaggio i18n generico (non i full_messages grezzi del model: evita "translation missing" nel
    # flash) per tutto ciò che non è previsto. I dettagli per-campo restano in details.
    def invalid_error(comment)
      Result.err(AppError.new(I18n.t("member.tickets.comments.errors.invalid"),
                              code: "R422-COMMENT-001", details: comment.errors.to_hash))
    end

    # Loop di collaborazione: l'autore diventa watcher; i menzionati (@handle, membri dell'org che
    # vedono il progetto) diventano watcher e vengono notificati. Il fan-out vero gira nel job (DispatchComment).
    def notify(comment)
      organization = @ticket.project.organization
      # The GitHub signature does not follow tickets: it writes, it does not read.
      Subscription.ensure_for(ticket: @ticket, account: @author, source: :commenter) unless comment.from_github?
      # CYRA-1205 — Parse resta org-wide (la chat la usa così): il confine del progetto lo mette Audience.
      mentioned = Notifications::Audience.call(
        ticket: @ticket, accounts: Mentions::Parse.call(text: comment.body, organization: organization) - [ @author ]
      )
      mentioned.each { |account| Subscription.ensure_for(ticket: @ticket, account: account, source: :mentioned) }
      ActiveRecord.after_all_transactions_commit do
        Ticketing::CommentNotifyJob.perform_later(comment_id: comment.id, mentioned_ids: mentioned.map(&:id))
      end
    end

    # Scarta i placeholder blank del form (hidden "" dell'input file array).
    # Array.wrap (non Array) per non spezzare un eventuale hash in coppie.
    def files
      Array.wrap(@params[:files]).reject(&:blank?)
    end
  end
end
