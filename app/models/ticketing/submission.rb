# frozen_string_literal: true

module Ticketing
  # The receipt outlives the resource so a late retry cannot recreate a deleted ticket.
  class Submission < ApplicationRecord
    belongs_to :account, class_name: "Accounts::Account"
    belongs_to :organization, class_name: "Organizations::Organization"

    def self.deliver(account:, organization:, request_id:, fingerprint:)
      # Serialize even the first two attempts, when there is no receipt row to lock yet.
      account.class.transaction do
        account.class.lock.find(account.id)
        receipt = find_or_initialize_by(account:, organization:, request_id:)
        if receipt.new_record?
          result = yield
          next result unless result.ok?

          receipt.update!(fingerprint:, resource_id: result.value.id)
        end
        receipt
      end
    end
  end
end
