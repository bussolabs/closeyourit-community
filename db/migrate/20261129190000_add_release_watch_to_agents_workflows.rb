# frozen_string_literal: true

# CYRA-1196 — the 30 minutes after a release proved in production, watched for new errors: when the
# watch ends, whether its one alert went out, and when the watch was closed.
class AddReleaseWatchToAgentsWorkflows < ActiveRecord::Migration[8.1]
  def change
    add_column :agents_workflows, :release_watch_ends_at, :datetime
    add_column :agents_workflows, :release_watch_alerted_at, :datetime
    add_column :agents_workflows, :release_watch_closed_at, :datetime
    add_index :agents_workflows, :release_watch_ends_at, name: "index_agents_workflows_release_watch_open",
                                                         where: "release_watch_ends_at IS NOT NULL AND release_watch_closed_at IS NULL"
  end
end
