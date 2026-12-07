# frozen_string_literal: true

# CYRA-1135 — a note counts as sent with the rejection for rework that carried it, not with the attempt that
# starts later: the link goes to the rejection's event. The table is new and holds no sent note yet.
class LinkTicketingReviewNotesToRejection < ActiveRecord::Migration[8.1]
  def change
    remove_reference :ticketing_review_notes, :sent_attempt, type: :uuid, index: true,
                                                             foreign_key: { to_table: :agents_attempts, on_delete: :nullify }
    add_reference :ticketing_review_notes, :sent_event, type: :uuid, index: true,
                                                        foreign_key: { to_table: :ticketing_events, on_delete: :nullify }
  end
end
