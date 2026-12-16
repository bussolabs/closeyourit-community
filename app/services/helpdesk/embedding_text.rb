# frozen_string_literal: true

require "digest"

module Helpdesk
  # The text embedded for a request and its staleness checksum (CYRA-943): what the visitor wrote
  # first. Never the address, the page or the answers.
  class EmbeddingText
    def self.call(request:)
      # Match the nightly scan even when two inbound messages share a timestamp.
      request.messages.select(&:direction_inbound?).min_by { |message| [ message.created_at, message.id ] }&.body.to_s
    end

    def self.checksum(request:, text: call(request: request))
      Digest::SHA256.hexdigest("#{Ai::Configuration.for_id(request.project.organization_id).embedding_version}\n#{text}")
    end
  end
end
