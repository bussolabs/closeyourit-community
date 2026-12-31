# frozen_string_literal: true

class LinkWorkflowUsageEvents < ActiveRecord::Migration[8.1]
  def change
    add_reference :agents_workflows, :usage_event, type: :uuid, foreign_key: { to_table: :analytics_event_definitions, on_delete: :nullify }
  end
end
