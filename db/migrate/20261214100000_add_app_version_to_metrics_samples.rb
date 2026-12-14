# frozen_string_literal: true

# Nullable on the partitioned parent. Historical samples can still supply the version in their payload.
class AddAppVersionToMetricsSamples < ActiveRecord::Migration[8.1]
  def change
    add_column :metrics_samples, :app_version, :string,
               comment: "Versione dell'app dichiarata dal client (contexts.app), null se non inviata"
  end
end
