# frozen_string_literal: true

module Servers
  # CYRA-1398 — a cleanup that failed for good, or was lost in a restart, would leave a hidden server with
  # all its history. Once an hour every deletion asked long enough ago is queued again: one still running
  # drops the copy (Servers::DeleteHostJob runs once per server).
  class ResumeDeletionsJob < ApplicationJob
    queue_as :maintenance

    GRACE = 30.minutes

    def perform
      Servers::Host.deletion_requested.where(deletion_requested_at: ...GRACE.ago)
                   .pluck(:id).each { |host_id| Servers::DeleteHostJob.perform_later(host_id) }
    end
  end
end
