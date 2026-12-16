# frozen_string_literal: true

# Explicit transport classification preserved by domain conversions; ambiguous codes alone never
# opt a failure into indefinite retries. CYRA-1281
module AiServiceOutage
  def self.===(error) = error.is_a?(AiServiceOutage)

  def initialize(...)
    super
    @organization_key = Current.organization&.id.to_s.presence || "platform"
    @service = self.class.name.include?("Embedding") ? "embedding" : "llm"
  end

  def organization_key = @organization_key ||= Current.organization&.id.to_s.presence || "platform"
  def service = @service ||= self.class.name.include?("Embedding") ? "embedding" : "llm"

  def to_app_error
    Ai::ServiceUnavailable.new(message, code: code, status: status,
                              organization_key: organization_key, service: service)
  end
end
