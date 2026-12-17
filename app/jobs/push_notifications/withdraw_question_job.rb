# frozen_string_literal: true

module PushNotifications
  # Withdraws the phone notification of a settled question, after the answer or the withdrawal has
  # committed (CYRA-1137). A question gone in the meantime is a no-op.
  class WithdrawQuestionJob < ApplicationJob
    queue_as :notifications

    def perform(question_id:)
      question = Ticketing::Question.find_by(id: question_id)
      return if question.nil?

      PushNotifications::WithdrawQuestion.call(question: question)
    end
  end
end
