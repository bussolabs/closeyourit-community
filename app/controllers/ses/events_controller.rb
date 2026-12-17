# frozen_string_literal: true

module Ses
  class EventsController < ActionController::API
    MAX_BYTES = 512.kilobytes

    def create
      return head :not_found unless Notifications.enabled?
      return head :payload_too_large if request.content_length.to_i > MAX_BYTES

      body = request.body.read(MAX_BYTES + 1).to_s
      return head :payload_too_large if body.bytesize > MAX_BYTES

      head Notifications.receive(body)
    end
  end
end
