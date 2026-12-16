# frozen_string_literal: true

module Ai
  class ServiceUnavailable < AppError
    include AiServiceOutage

    def initialize(message, code:, status:, organization_key:, service:)
      super(message, code: code, status: status)
      @organization_key = organization_key
      @service = service
    end
  end
end
