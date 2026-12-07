# frozen_string_literal: true

# Scheda del singolo monitor (CLI show): i campi di MonitorSerializer più l'esito dell'ultimo tentativo,
# con motivo, codice e ora come nella riga della pagina web (CYRA-1280). Solo sulla show: nell'elenco
# costerebbe una query per monitor.
class MonitorDetailSerializer < MonitorSerializer
  attribute :last_check do |monitor|
    check = monitor.checks.order(checked_at: :desc).first
    next if check.nil?

    { up: check.up, error: check.error, status_code: check.status_code,
      response_time_ms: check.response_time_ms, checked_at: check.checked_at }
  end
end
