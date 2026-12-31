# frozen_string_literal: true

class AddCostInputsToWorkflows < ActiveRecord::Migration[8.1]
  def change
    add_column :agents_workflows, :cost_inputs, :jsonb, null: false, default: {}
  end
end
