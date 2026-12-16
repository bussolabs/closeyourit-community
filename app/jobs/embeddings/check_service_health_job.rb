# frozen_string_literal: true

module Embeddings
  # Controllo periodico (recurring.yml, ogni 5 minuti) che il servizio di embedding risponda.
  #
  # Perché serve (CYEM-2): ricerca semantica, collegamento fra errori/ticket/pagine e deduplica
  # degradano IN SILENZIO quando il servizio è giù — è una scelta di progetto esplicita in
  # Embeddings::EmbedText, e va bene per l'utente, che non deve vedere errori tecnici. Il costo è
  # che nessuno se ne accorge: è già capitato, ed è durato un giorno e mezzo prima che qualcuno
  # notasse a mano.
  #
  # Perché passa da EmbedText e non da un ping al servizio: la smoke esistente (bin/smoke del repo
  # embedding) gira DENTRO il container e prova solo che il servizio parli a se stesso, quindi non
  # può accorgersi che il guasto sta nel percorso fra chi chiede e chi risponde — che è esattamente
  # com'è andata (il redeploy di Rails cambiava il nome del container e spezzava la rotta). Qui si
  # esce dalla stessa porta delle feature vere: stesso EMBED_BASE_URL, stesso client, stesso errore.
  # Nemmeno Uptime può farlo: Uptime::Ping rifiuta gli indirizzi privati, e il servizio vive sulla
  # rete interna.
  #
  # Explicit outages share the durable incident and retry policy with data jobs. The cache below
  # retains the existing health behavior only for unclassified errors. CYRA-1281
  class CheckServiceHealthJob < ApplicationJob
    queue_as :maintenance
    wait_out_ai_outage

    # Testo minimo: l'esito interessa, il vettore no. Non tocca il DB e non finisce in nessun indice.
    PROBE_TEXT = "healthcheck"
    DOWN_KEY = "embeddings:service_health:down"

    # These backfills enqueue only stale entries after the service recovers.
    RECOVERY_JOBS = %w[
      Ticketing::BackfillEmbeddingsJob
      Errors::BackfillEmbeddingsJob
      Knowledge::BackfillEmbeddingsJob
      Ideas::BackfillEmbeddingsJob
      Helpdesk::BackfillEmbeddingsJob
      Wikitech::BackfillEmbeddingsJob
    ].freeze

    def perform
      # Spegnere gli embedding è una scelta, non un guasto: avvisare per una funzione disattivata
      # di proposito è il modo più rapido per far ignorare gli avvisi veri.
      return if Ai::Feature.disabled?(:embeddings)

      was_down = Ai::Outage.exists?(organization_key: "platform", service: "embedding", reported_at: ..Time.current) || Rails.cache.read(DOWN_KEY) == true
      result = Embeddings::EmbedText.call(text: PROBE_TEXT)
      if result.ok?
        Ai::Outage.recovered(service: "embedding")
        recovered if was_down
        return
      end

      error = result.error
      raise error if error.is_a?(AiServiceOutage)
      Rails.logger.error(
        "Embeddings::CheckServiceHealthJob il servizio di embedding non risponde " \
        "(#{error.code}): #{error.message} — ricerca semantica, collegamenti e deduplica " \
        "stanno degradando in silenzio"
      )
      return if was_down

      Rails.cache.write(DOWN_KEY, true, expires_in: 1.day)
      notify(error)
    end

    private

    # Clear the marker first to avoid duplicate backfills after a queue interruption.
    def recovered
      Rails.cache.delete(DOWN_KEY)
      RECOVERY_JOBS.each { |name| name.constantize.perform_later }
    end

    # A platform alert: it reaches only the gods (CYRA-875).
    def notify(error) = Alerting::PlatformAlert.notify(event_type: "embedding_down", value: error.code)
  end
end
