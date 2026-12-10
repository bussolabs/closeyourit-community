# frozen_string_literal: true

# CYRA-1403 — the newest automator the organization's machines ran when the work was set aside.
class AddSetAsideAutomatorVersionToAgentsWorkflows < ActiveRecord::Migration[8.1]
  def change
    add_column :agents_workflows, :set_aside_automator_version, :string
  end
end
