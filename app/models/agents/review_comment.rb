# frozen_string_literal: true

module Agents
  # CYRA-1136 — a GitHub review thread a person chose for the next autopilot round. The text is copied at
  # sending time, so the agent reads what the person chose even if the thread changes afterwards.
  # Pending (no attempt) until an accepted delivery addresses it; then the server resolves it on GitHub.
  class ReviewComment < ApplicationRecord
    # Longer comments are cut when copied: the agent reads them as material, and a cap keeps it so.
    BODY_LIMIT = 4000

    belongs_to :workflow, class_name: "Agents::Workflow", inverse_of: :review_comments
    belongs_to :received_by, class_name: "Agents::Attempt", optional: true
    belongs_to :attempt, class_name: "Agents::Attempt", optional: true
    belongs_to :sent_by, class_name: "Accounts::Account", optional: true

    scope :pending, -> { where(attempt_id: nil) }
    scope :unresolved, -> { where(resolved_at: nil) }

    validates :thread_id, :repository_full_name, :pull_number, :body, presence: true

    def finding
      { severity: "github_comment", source: "github_review_thread", thread_id: thread_id,
        title: ([ location.presence, author_login ].compact.join(" — ").presence || thread_id).first(200),
        detail: body.truncate(600), path: path&.first(512), line: line,
        author: author_login&.first(100), outdated: outdated }
    end

    # Where the comment sits, for a person and for the agent: "app/models/user.rb:12".
    def location = [ path, line ].compact.join(":")
  end
end
