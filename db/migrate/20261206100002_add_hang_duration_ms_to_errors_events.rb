# frozen_string_literal: true

# CYRA-1143 — how long the app stopped responding, per occurrence: only a valid duration (more than zero,
# at most one hour) is written, otherwise it stays null. Nullable without default: no rewrite of the
# partitioned table.
class AddHangDurationMsToErrorsEvents < ActiveRecord::Migration[8.1]
  def change
    add_column :errors_events, :hang_duration_ms, :integer,
               comment: "Durata del blocco in ms, solo se valida (0 < durata <= 1 ora); null per gli errori"
  end
end
