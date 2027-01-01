# frozen_string_literal: true

module Ticketing
  module Questions
    # A person's answer to one question, from the Questions tab or the CLI. CYRA-1002
    class Reply < ApplicationService
      # `choice` is the 1-based number of a proposed answer (CYRA-1033): the answer reads as its label and
      # remembers which one was clicked. A choice and typed text together are refused, not merged.
      def initialize(question:, author:, body:, choice: nil)
        @question = question
        @author = author
        @body = body
        @choice = choice.presence&.to_i
      end

      def call
        return invalid_choice if @choice && (@body.present? || @question.choice_label(@choice).nil?)

        body = @choice ? @question.choice_label(@choice) : @body
        Answer.call(question: @question, author: @author, body: body, choice_index: @choice)
      end

      private

      def invalid_choice
        Result.err(AppError.new(I18n.t("member.tickets.questions.errors.invalid_choice"), code: "R422-QUESTION-003"))
      end
    end
  end
end
