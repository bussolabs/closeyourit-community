# frozen_string_literal: true

module Ingest
  # Each month enforces its own unique index. Serialize only the lookup and insert
  # for a project and stream, with one lock per batch regardless of the item count.
  module PartitionedBatch
    def self.insert(model, rows, key: :event_id, returning: %w[id])
      return ActiveRecord::Result.empty if rows.empty?

      project_id = rows.first.fetch(:project_id)
      raise ArgumentError, "Mixed project batch" unless rows.all? { |row| row.fetch(:project_id) == project_id }

      ApplicationRecord.transaction do
        lock = Digest::SHA256.digest("batch:#{model.table_name}:#{project_id}").unpack1("q>")
        bind = ActiveRecord::Relation::QueryAttribute.new("batch_key", lock, ActiveRecord::Type::Integer.new(limit: 8))
        ApplicationRecord.connection.select_value("SELECT pg_advisory_xact_lock($1)::text", "Batch identity lock", [ bind ])
        existing = model.where(project_id:, key => rows.pluck(key)).pluck(key).to_set
        fresh = rows.reject { |row| existing.include?(row.fetch(key)) }
        fresh.empty? ? ActiveRecord::Result.empty : model::Bulk.insert_all(fresh, returning:)
      end
    end
  end
end
