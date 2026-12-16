# frozen_string_literal: true

module Ideas
  # Unchanged content needs no new vector. Temporary outages retain the original work
  # on the embeddings queue, while permanent failures remain visible.
  class EmbedIdeaJob < ApplicationJob
    # CYRA-649 — corsia propria, MAI :ingest: un embed è una chiamata al servizio che gira sulla
    # stessa macchina e ne consuma la CPU, e i backfill notturni ne accodano migliaia insieme.
    # Sulla corsia dei dati mettevano in fila l'arrivo dei server e li facevano sembrare giù.
    queue_as :embeddings
    wait_out_ai_outage

    def perform(idea_id:)
      idea = Ideas::Idea.find_by(id: idea_id)
      return if idea.nil?
      Current.organization = idea.project.organization # runs with this organization's AI settings (CYRA-914)

      checksum = Ideas::EmbeddingText.checksum(idea: idea)
      return if idea.embedding.present? && idea.embedding_checksum == checksum

      result = Embeddings::EmbedText.call(text: Ideas::EmbeddingText.call(idea: idea),
                                          label: "Ideas::Idea #{idea.id}")
      raise result.error if result.err?

      # update_columns: colonne infrastrutturali — niente validazioni/callback/updated_at. Qui
      # updated_at conta doppio: la bacheca ORDINA per ultimo movimento (CYRA-360), e un embedding
      # ricalcolato di notte dal backfill spingerebbe in cima idee che nessuno ha toccato.
      idea.update_columns(embedding: result.value, embedding_checksum: checksum,
                          embedded_at: Time.current,
                          embedding_version: Ai::Configuration.current.embedding_version)
    end
  end
end
