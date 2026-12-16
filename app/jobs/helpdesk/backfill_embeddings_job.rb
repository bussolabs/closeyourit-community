# frozen_string_literal: true

module Helpdesk
  # Re-embeds the requests whose checksum is stale (never embedded, text changed, or a new embedding
  # model), like its ticket, error, knowledge and idea twins. Runs daily and after a model change
  # (Embeddings::ResizeColumnsJob, CYRA-914 P8).
  class BackfillEmbeddingsJob < ApplicationJob
    queue_as :batch

    def perform
      rows = Helpdesk::Request.select(
        :id, :embedding_checksum, :project_id,
        "embedding IS NOT NULL AS has_embedding"
      )
      rows.includes(:project).find_in_batches do |requests|
        bodies = first_inbound_bodies(requests.select { |request| request[:has_embedding] })
        requests.each do |request|
          next if request[:has_embedding] &&
                  request.embedding_checksum == Helpdesk::EmbeddingText.checksum(request: request, text: bodies[request.id].to_s)

          Helpdesk::EmbedRequestJob.perform_later(request_id: request.id)
        end
      end
    end

    private

    def first_inbound_bodies(requests)
      Helpdesk::Message.where(request_id: requests.map(&:id), direction: :inbound)
                       .order(:request_id, :created_at, :id)
                       .pluck(Arel.sql("DISTINCT ON (request_id) request_id"), :body).to_h
    end
  end
end
