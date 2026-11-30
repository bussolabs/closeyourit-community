# frozen_string_literal: true

module Jobs
  # Retention delle concessioni device-flow della CLI (CYRA-1201).
  #
  # Una concessione vive TTL_DEVICE_GRANT (15 minuti), poi il poll risponde comunque `expired_token`:
  # dopo resta solo scritta. L'avvio è anonimo, quindi senza potatura la tabella cresce con ogni
  # tentativo mai concluso. Si pota in qualunque stato: anche una concessione consegnata, scaduta, non
  # serve più — il token che ha emesso vive per conto suo (la FK è sulla concessione, non sul token).
  class PruneDeviceGrantsJob < ApplicationJob
    queue_as :batch

    def perform
      ::Accounts::DeviceGrant
        .where(expires_at: ..Accounts::Constants::DEVICE_GRANT_RETENTION.ago)
        .delete_all
    end
  end
end
