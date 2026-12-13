# frozen_string_literal: true

module Servers
  # CYRA-1398 — deleting a server, the part that answers the person: under the host lock it is marked,
  # revoked (the probe gets 403, alerts skip it) and loses credentials and project links. Months of
  # history go afterwards, in batches, in Servers::DeleteHostJob. Asking twice keeps the first instant.
  class RequestDeletion < ApplicationService
    def initialize(host:) = @host = host

    def call
      now = Time.current
      # Same lock as the enrollment that issues a credential: a push racing this request either got its
      # credential before (withdrawn here) or sees the server revoked and gets none.
      @host.with_lock do
        @host.update_columns(deletion_requested_at: @host.deletion_requested_at || now,
                             revoked_at: @host.revoked_at || now, reenrollment_requested_at: nil, updated_at: now)
        @host.host_tokens.active.update_all(revoked_at: now)
        @host.environment_links.delete_all
      end
      Servers::DeleteHostJob.perform_later(@host.id)
      Servers::Broadcast.stats(@host.organization_id)
      Result.ok(@host)
    end
  end
end
