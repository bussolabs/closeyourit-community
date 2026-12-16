# Politica di ritentativo comune a tutti i lavori in background (CYRA-713).
#
# Prima si riprovava OGNI `StandardError` tre volte, quindi anche un `NoMethodError`: un difetto del
# programma che il secondo tentativo ripete identico. Su un fornitore a pagamento quel giro triplica
# il costo di ogni errore, e chi guarda i guasti li vede arrivare con l'attesa crescente di due
# tentativi inutili addosso. Ora si riprova solo ciò che può guarire da sé (`TransientFailure`).
#
# Tutto il resto FALLISCE subito — fallisce, non viene scartato: un difetto va visto. Uno
# `discard_on` su `NoMethodError` e parenti lo lascerebbe nell'elenco dei lavori finiti bene, e
# nessuno saprebbe che non è successo niente.
#
# I job devono restare idempotenti: un ritentativo ripete il lavoro, non lo raddoppia.
class ApplicationJob < ActiveJob::Base
  MAX_ATTEMPTS = 3

  retry_on TransientFailure, wait: :polynomially_longer, attempts: MAX_ATTEMPTS

  # Se il record sottostante non esiste più, scartare invece di ritentare all'infinito.
  discard_on ActiveJob::DeserializationError

  # Initial retries use Solid Queue; prolonged outages use the primary-database work registry.
  AI_OUTAGE_ATTEMPTS = 6
  AI_OUTAGE_WAIT = ->(executions) { [ (executions**2).minutes, 55.minutes ].min + rand(0..59).seconds }

  # Declare after domain retry_on handlers. Only explicit AI outages enter durable recovery.
  # Other transient errors retain their original attempt budget and reporting. CYRA-1281
  def self.wait_out_ai_outage(attempts: AI_OUTAGE_ATTEMPTS, wait: AI_OUTAGE_WAIT, &on_give_up)
    include AiOutageRetry
    rescue_from(AiServiceOutage) do |error|
      executions = executions_for([ TransientFailure ])
      Ai::Outage.failed(error, report: executions >= attempts)
      if executions < attempts
        retry_job wait: wait.call(executions), error: error
      else
        on_give_up&.call(self, error)
        ai_work_item.update!(state: "deferred", payload: serialize, dispatched_at: nil,
                             next_attempt_at: Time.current + wait.call(executions))
      end
    end
  end
end
