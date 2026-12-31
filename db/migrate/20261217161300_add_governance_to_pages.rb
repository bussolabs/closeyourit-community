# frozen_string_literal: true

class AddGovernanceToPages < ActiveRecord::Migration[8.1]
  def change
    add_column :knowledge_pages, :governance, :jsonb, null: false, default: {}
  end
end
