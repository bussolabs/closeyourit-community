# frozen_string_literal: true

# CYRA-1424 — when the trial release of the declared commit finished well on staging, read from GitHub.
# Where the project has a staging channel, the wait before production counts from here.
class AddCloserStagingDeployedAtToAgentsWorkflows < ActiveRecord::Migration[8.1]
  def change
    add_column :agents_workflows, :closer_staging_deployed_at, :datetime
  end
end
