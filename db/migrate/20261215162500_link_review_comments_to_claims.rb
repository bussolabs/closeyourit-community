# frozen_string_literal: true

# A claim may stop or deliver a different pull request. Only its own selection is eligible for resolution.
class LinkReviewCommentsToClaims < ActiveRecord::Migration[8.1]
  def change
    add_reference :agents_review_comments, :received_by, type: :uuid,
                  foreign_key: { to_table: :agents_attempts, on_delete: :nullify }
  end
end
