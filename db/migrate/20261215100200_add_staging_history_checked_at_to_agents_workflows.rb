# frozen_string_literal: true

# CYRA-1427 — when the history of the trial releases on staging was last rebuilt in full: production needs one
# made after the end of the wait. Additive and nullable: rows before it simply wait for their next check.
class AddStagingHistoryCheckedAtToAgentsWorkflows < ActiveRecord::Migration[8.1]
  def change
    add_column :agents_workflows, :staging_history_checked_at, :datetime
  end
end
