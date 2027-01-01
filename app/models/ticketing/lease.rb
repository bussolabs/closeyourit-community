# frozen_string_literal: true

module Ticketing
  # Who took charge of a ticket, and until when. It is a notice, not a lock: anyone may still work on the
  # ticket. There is one row per ticket; an expired one counts for nothing until someone takes it over.
  class Lease < ApplicationRecord
    belongs_to :ticket, class_name: "Ticketing::Ticket", inverse_of: :lease
    belongs_to :account, class_name: "Accounts::Account", inverse_of: false

    validates :run_id, :expires_at, presence: true

    def active_at?(time) = expires_at > time
  end
end
