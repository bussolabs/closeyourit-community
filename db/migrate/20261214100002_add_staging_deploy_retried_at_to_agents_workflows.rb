# frozen_string_literal: true

class AddStagingDeployRetriedAtToAgentsWorkflows < ActiveRecord::Migration[8.1]
  def change
    add_column :agents_workflows, :staging_deploy_retried_at, :datetime
  end
end
