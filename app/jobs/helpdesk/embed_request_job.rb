# frozen_string_literal: true

module Helpdesk
  # Unchanged content needs no new vector. Temporary outages retain the original work
  # on the embeddings queue, while permanent failures remain visible.
  class EmbedRequestJob < ApplicationJob
    queue_as :embeddings
    wait_out_ai_outage

    def perform(request_id:)
      request = Helpdesk::Request.find_by(id: request_id)
      return if request.nil?
      Current.organization = request.project.organization # runs with this organization's AI settings (CYRA-914)

      checksum = Helpdesk::EmbeddingText.checksum(request: request)
      return if request.embedding.present? && request.embedding_checksum == checksum

      result = Embeddings::EmbedText.call(text: Helpdesk::EmbeddingText.call(request: request),
                                          label: "Helpdesk::Request #{request.id}")
      raise result.error if result.err?

      # update_columns: infrastructure columns, no validations and no updated_at.
      request.update_columns(embedding: result.value, embedding_checksum: checksum,
                             embedded_at: Time.current,
                             embedding_version: Ai::Configuration.current.embedding_version)
    end
  end
end
