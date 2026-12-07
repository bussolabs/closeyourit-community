# frozen_string_literal: true

module Replays
  # Cancella dallo storage i file dei chunk di un gruppo di sessioni già potate da Replays::PruneJob
  # (CYRA-1271), che lo accoda dopo il commit. Coda `default`, quella dei purge di ActiveStorage: la
  # `batch` della pulizia notturna resta libera per gli altri giri.
  #
  # Ordine voluto: PRIMA il file, POI la scheda. `Blob#purge` di Rails fa il contrario — se lo storage
  # rifiuta, il file resta su S3 senza più nessuna riga che lo nomini, e un replay è PII. Così invece la
  # scheda sopravvive al fallimento e il prossimo tentativo (o la passata notturna sugli orfani) la
  # ritrova. Idempotente: una scheda già sparita si salta, un file già cancellato non dà errore, un blob
  # di nuovo agganciato a qualcosa non si tocca.
  class PurgeChunksJob < ApplicationJob
    queue_as :default

    def perform(blob_ids)
      failures = []
      ActiveStorage::Blob.where(id: blob_ids).find_each do |blob|
        next if blob.attachments.exists?

        blob.delete
        blob.destroy!
      rescue StandardError => e
        # Un file che non si cancella non ferma gli altri del gruppo; l'errore però si rialza in fondo,
        # perché il job risulti fallito e si riprovi.
        Rails.logger.warn("[replays] purge del chunk #{blob.id} fallito: #{e.class}: #{e.message}")
        failures << e
      end
      raise failures.first if failures.any?
    end
  end
end
