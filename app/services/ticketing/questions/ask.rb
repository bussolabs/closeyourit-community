# frozen_string_literal: true

module Ticketing
  module Questions
    # Asks a question on a ticket (CYRA-779).
    #
    # Asking is open to everyone: it is a conversation, not a decision on the work. A BLOCKING question is one:
    # no Puck starts the ticket while it is open, so the caller checks the permission and this service only
    # records what it is asked.
    #
    # It notifies nobody: the question waits in the ticket's Questions tab. CYRA-782
    class Ask < ApplicationService
      def initialize(ticket:, author:, body:, blocking: false, audience: :internal)
        @ticket = ticket
        @author = author
        @body = body
        @blocking = blocking
        @audience = audience
      end

      def call
        question = @ticket.questions.new(author: @author, body: @body, blocking: @blocking, audience: @audience)
        return invalid(question) unless question.save

        # Dentro nessuna transazione aperta dal chiamante: la cronologia si scrive dopo il salvataggio
        # riuscito, ed è ciò che rende la domanda visibile nella storia del ticket anche prima che
        # esista una pagina che la mostri.
        Ticketing::RecordActivity.call(
          ticket: @ticket, action: "question_asked", actor: @author,
          data: { question_id: question.id, blocking: question.blocking }
        )
        Result.ok(question)
      end

      private

      def invalid(question)
        Result.err(AppError.new(I18n.t("member.tickets.questions.errors.invalid"),
                                code: "R422-QUESTION-001", details: question.errors.to_hash))
      end
    end
  end
end
