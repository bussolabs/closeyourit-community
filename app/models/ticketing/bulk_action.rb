# frozen_string_literal: true

module Ticketing
  # A bulk change made from «Da riordinare» (CYRA-1149). `entries` keeps each changed ticket as it was
  # before and as it was left, so the undo restores without guessing and skips tickets changed since.
  # Only the author undoes it, once, within Constants::TIDY_UNDO_WINDOW.
  class BulkAction < ApplicationRecord
    belongs_to :organization, class_name: "Organizations::Organization"
    belongs_to :actor, class_name: "Accounts::Account"

    # close = done; set_aside = closed as not done; move = another milestone; duplicate = closed and
    # linked to its twin.
    enum :kind, { close: 0, set_aside: 1, move: 2, duplicate: 3 }, prefix: true, validate: true

    scope :undoable_by, lambda { |account, now = Time.current|
      where(actor_id: account.id, undone_at: nil).where(created_at: (now - Constants::TIDY_UNDO_WINDOW)..)
    }

    def expired?(now = Time.current) = created_at <= now - Constants::TIDY_UNDO_WINDOW

    def undone? = undone_at.present?

    def authored_by?(account) = account.present? && actor_id == account.id

    def undoable_by?(account, now = Time.current) = authored_by?(account) && !undone? && !expired?(now)

    def ticket_count = entries.size
  end
end
