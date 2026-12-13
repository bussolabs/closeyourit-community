# frozen_string_literal: true

module Servers
  # CYRA-1398 — the slow half of deleting a server (Servers::RequestDeletion marks it): history goes in
  # batches like Servers::PruneJob, then the row. A stopped run leaves only what is still there and the
  # next attempt resumes from it; Servers::ResumeDeletionsJob requeues it when retries run out. One run
  # per server: a copy queued meanwhile is dropped.
  class DeleteHostJob < ApplicationJob
    queue_as :batch
    limits_concurrency to: 1, key: ->(host_id) { "servers:delete_host:#{host_id}" },
                       duration: 1.hour, on_conflict: :discard
    # Locks and dropped connections already retry (TransientFailure); a batch cut by the statement
    # timeout on a busy night heals the same way, and the next attempt resumes from what is left.
    retry_on ActiveRecord::QueryCanceled, wait: :polynomially_longer, attempts: MAX_ATTEMPTS

    BATCH_SIZE = 5_000
    HISTORY = [ Servers::Sample, Servers::ContainerSample, Servers::SampleRollup,
                Servers::Journal::Entry, Servers::Action ].freeze

    def perform(host_id)
      host = Servers::Host.find_by(id: host_id)
      # Already gone (a previous run finished) or never marked: nothing to delete.
      return if host.nil? || !host.deletion_requested?

      HISTORY.each { |model| model.where(host_id: host.id).in_batches(of: BATCH_SIZE).delete_all }
      # Rows written while this ran (an ingest already queued) go with the host in one statement each.
      host.destroy!
      Servers::Broadcast.stats(host.organization_id)
    end
  end
end
