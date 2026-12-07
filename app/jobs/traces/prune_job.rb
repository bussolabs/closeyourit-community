# frozen_string_literal: true

module Traces
  # CYRA-1271 — a gruppi di BATCH_SIZE tracce e non più blocco, svuotamento, riconteggio e update per
  # ogni traccia: le istruzioni per gruppo sono fisse, qualunque sia il numero di tracce.
  class PruneJob < ApplicationJob
    queue_as :batch

    BATCH_SIZE = 1000

    def perform
      global_days = Settings::Global.instance.traces_retention_days
      Projects::Project.includes(:organization).find_each do |project|
        cutoff = Retention.for(project, global_days: global_days).days.ago
        loop { break if prune_batch(project, cutoff) < BATCH_SIZE }
      end
    end

    private

    # Le tracce del gruppo restano bloccate fino al commit, nello stesso ordine (per id) di
    # Traces::Ingest::Record#lock_traces: un arrivo concorrente aspetta invece di incrociarsi, e non può
    # aggiungere parti a una traccia che stiamo per eliminare. Le parti rimaste si CONTANO, come prima:
    # un conteggio sbagliato si corregge da sé.
    def prune_batch(project, cutoff)
      Traces::Trace.transaction do
        expired = project.trace_spans.where(first_received_at: ...cutoff)
        ids = project.traces.where(id: expired.select(:trace_record_id)).order(:id).limit(BATCH_SIZE).lock.pluck(:id)
        expired = expired.where(trace_record_id: ids)
        removed = expired.group(:trace_record_id).count
        expired.delete_all
        refresh_counts(removed)
        project.traces.where(id: ids, retained_spans_count: 0).delete_all
        ids.size
      end
    end

    def refresh_counts(removed)
      return if removed.empty?

      Traces::Trace.connection.exec_update(Traces::Trace.sanitize_sql_array([ <<~SQL.squish, Time.current, removed.to_json ]))
        UPDATE traces
        SET expired_spans_count = traces.expired_spans_count + removed.n::bigint,
            retained_spans_count = (SELECT COUNT(*) FROM traces_spans s WHERE s.trace_record_id = traces.id),
            updated_at = ?
        FROM jsonb_each_text(?::jsonb) AS removed(id, n)
        WHERE traces.id = removed.id::uuid
      SQL
    end
  end
end
