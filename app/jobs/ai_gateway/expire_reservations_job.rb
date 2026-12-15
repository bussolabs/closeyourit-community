# frozen_string_literal: true

module AiGateway
  class ExpireReservationsJob < ApplicationJob
    queue_as :maintenance
    limits_concurrency to: 1, key: "periodic", duration: 5.minutes, on_conflict: :discard

    def perform
      TranscriptionReservation.expired.delete_all
    end
  end
end
