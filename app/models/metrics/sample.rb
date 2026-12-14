# frozen_string_literal: true

module Metrics
  # Occorrenza immutabile di una metrica lenta (solo created_at). project_id denormalizzato per
  # retention/scoping senza join sul gruppo. Idempotente su sample_id (replay/at-least-once).
  class Sample < ApplicationRecord
    # CYRA-750 — la tabella è divisa a fette mensili su `created_at`: da qui la chiave primaria
    # riportata a `id` e il gemello per la scrittura in blocco.
    include PartitionedTable

    # Android's Configuration.label grammar. Use the same bounds for the column and historical JSON.
    VERSION_LABEL = "[A-Za-z0-9][A-Za-z0-9._@+/-]{0,127}"
    VERSION_PATTERN = /\A#{VERSION_LABEL}\z/
    APP_VERSION_SQL = <<~SQL.squish.freeze
      CASE
        WHEN metrics_samples.app_version ~ '^#{VERSION_LABEL}$' THEN metrics_samples.app_version
        WHEN jsonb_typeof(metrics_samples.payload->'release') = 'string'
          AND metrics_samples.payload->>'release' ~ '^#{VERSION_LABEL}$' THEN metrics_samples.payload->>'release'
        WHEN jsonb_typeof(metrics_samples.payload #> '{contexts,app,app_version}') = 'string'
          AND metrics_samples.payload #>> '{contexts,app,app_version}' ~ '^#{VERSION_LABEL}$'
          THEN metrics_samples.payload #>> '{contexts,app,app_version}'
      END
    SQL

    def self.declared_version(payload)
      return unless payload.is_a?(Hash)

      contexts = payload["contexts"]
      app = contexts["app"] if contexts.is_a?(Hash)
      valid_version(payload["release"]) || (valid_version(app["app_version"]) if app.is_a?(Hash))
    end

    def self.valid_version(value)
      value if value.is_a?(String) && VERSION_PATTERN.match?(value)
    end

    def effective_app_version
      self.class.valid_version(app_version) || self.class.declared_version(payload)
    end

    belongs_to :group, class_name: "Metrics::Group", inverse_of: :samples
    belongs_to :project, class_name: "Projects::Project", inverse_of: :metric_samples

    enum :kind, { slow_query: 0, slow_method: 1, performance_issue: 2 }, prefix: true

    validates :sample_id, presence: true, uniqueness: { scope: :project_id }
    validates :occurred_at, presence: true
    validates :duration_ms, presence: true
  end
end
