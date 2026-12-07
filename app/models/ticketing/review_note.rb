# frozen_string_literal: true

module Ticketing
  # A reviewer's note on one line or a group of lines of the code a machine delivered (CYRA-1135).
  # Lines are those of the new file at `head_sha`, the delivery the note was written on. `sent_at` and
  # `sent_event` mark the rejection for rework that carried it to the machine; editing the text puts it
  # back among the unsent.
  class ReviewNote < ApplicationRecord
    self.table_name = "ticketing_review_notes"

    PATH_MAX_CHARS = 1_000

    belongs_to :ticket, class_name: "Ticketing::Ticket", inverse_of: :review_notes
    belongs_to :author, class_name: "Accounts::Account"
    belongs_to :sent_event, class_name: "Ticketing::Event", optional: true

    normalizes :body, with: ->(value) { LengthBudget.normalize_newlines(value).strip }
    normalizes :path, with: ->(value) { value.to_s.strip.delete_prefix("/") }

    validates :body, presence: true, length: { maximum: Ticketing::Constants::REVIEW_NOTE_MAX_CHARS }
    validates :path, presence: true, length: { maximum: PATH_MAX_CHARS }
    validates :start_line, numericality: { only_integer: true, greater_than: 0 }
    validates :end_line, numericality: { only_integer: true, greater_than_or_equal_to: :start_line }
    validate :author_belongs_to_organization

    before_save :mark_unsent, if: -> { persisted? && will_save_change_to_body? }

    scope :pending, -> { where(sent_at: nil) }
    scope :ordered, -> { order(:path, :start_line, :created_at) }

    def sent? = sent_at.present?

    def single_line? = start_line == end_line

    # Written on a delivery other than the one shown now: its lines may have moved since.
    def outdated?(current_head_sha)
      head_sha.present? && current_head_sha.present? && head_sha != current_head_sha
    end

    # Ticketing::RejectReview calls this inside the transaction of a rejection for rework: the unsent notes
    # leave with that rejection and stay tied to its event, or the rejection does not happen at all.
    def self.mark_sent!(ticket:, event:, now: Time.current)
      where(ticket:).pending.update_all(sent_at: now, sent_event_id: event.id, updated_at: now)
    end

    private

    def mark_unsent
      self.sent_at = nil
      self.sent_event_id = nil
    end

    # Same tenant guard as Ticketing::Comment: the author is a member of the ticket's organization.
    def author_belongs_to_organization
      org_id = ticket&.project&.organization_id
      return if org_id.blank? || author.blank?
      return if Connections::Membership.exists?(account_id: author.id, organization_id: org_id)

      errors.add(:author, :not_member)
    end
  end
end
