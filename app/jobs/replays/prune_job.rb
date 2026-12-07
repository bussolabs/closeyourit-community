# frozen_string_literal: true

module Replays
  # Pota le sessioni di replay oltre la retention del progetto (pref `replay_retention_days`,
  # altrimenti REPLAY_RETENTION_DEFAULT_DAYS). Un replay è PII pesante: i byte devono sparire davvero
  # da S3, non solo le righe. Daily (recurring.yml).
  #
  # CYRA-1271 — a gruppi di BATCH_SIZE e non più un `destroy` per sessione (una transazione, un
  # purge e un file per volta: con migliaia di sessioni la notte non bastava). Per ogni gruppo, in
  # una sola transazione, si annotano i blob dei chunk e si tolgono collegamenti e sessioni; i file li
  # cancella Replays::PurgeChunksJob, accodato DOPO il commit, che toglie la scheda del blob solo a
  # file cancellato. La garanzia sui byte resta per due vie: la scheda sopravvive a un purge fallito e
  # `requeue_orphans` la ritrova la notte dopo.
  class PruneJob < ApplicationJob
    queue_as :batch

    BATCH_SIZE = 1000
    # Un chunk si carica PRIMA di essere agganciato (CYRA-793): un blob giovane senza collegamento può
    # essere un caricamento in corso, non un orfano.
    ORPHAN_GRACE = 1.day

    def perform
      # Prima degli orfani di stanotte: i blob dei gruppi qui sotto hanno già il loro purge accodato.
      requeue_orphans
      Projects::Project.find_each do |project|
        cutoff = retention_days(project).days.ago
        scope = project.replay_sessions.where(created_at: ..cutoff)
        loop { break if prune_batch(scope) < BATCH_SIZE }
      end
    end

    private

    # Numero fisso di istruzioni per gruppo, qualunque sia il numero di sessioni e di chunk. Il blocco
    # sulle sessioni ferma un `append_chunks!` concorrente (che aggancia sotto lo stesso blocco): nessun
    # collegamento nuovo può comparire tra la lettura dei blob e la loro cancellazione.
    def prune_batch(scope)
      Replays::Session.transaction do
        ids = scope.order(:id).limit(BATCH_SIZE).lock.pluck(:id)
        attachments = ActiveStorage::Attachment.where(record_type: Replays::Session.name, record_id: ids)
        blob_ids = attachments.pluck(:blob_id)
        attachments.delete_all
        Replays::Session.where(id: ids).delete_all
        ActiveRecord.after_all_transactions_commit { enqueue_purge(blob_ids) }
        ids.size
      end
    end

    # Rete di sicurezza per i file rimasti (R-1): un purge fallito, un accodamento perso tra commit e
    # enqueue, un caricamento interrotto la cui pulizia non è riuscita. Sono blob di chunk (solo loro
    # portano `replay_uncompressed_bytes`) senza più collegamenti: si riaccodano, il purge è idempotente.
    def requeue_orphans
      ActiveStorage::Blob
        .where("active_storage_blobs.metadata LIKE ?", "%\"replay_uncompressed_bytes\"%")
        .where(created_at: ...ORPHAN_GRACE.ago)
        .where("NOT EXISTS (SELECT 1 FROM active_storage_attachments a WHERE a.blob_id = active_storage_blobs.id)")
        .in_batches(of: BATCH_SIZE) { |batch| enqueue_purge(batch.pluck(:id)) }
    end

    def enqueue_purge(blob_ids)
      ActiveJob.perform_all_later(blob_ids.each_slice(BATCH_SIZE).map { |slice| Replays::PurgeChunksJob.new(slice) })
    end

    def retention_days(project)
      (project.replay_retention_days.presence || Replays::Constants::RETENTION_DEFAULT_DAYS).to_i
    end
  end
end
