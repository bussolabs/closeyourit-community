# frozen_string_literal: true

class AddLaunchDraftToAgentsWorkflows < ActiveRecord::Migration[8.1]
  def change
    add_column :agents_workflows, :launch_draft, :jsonb
  end
end
