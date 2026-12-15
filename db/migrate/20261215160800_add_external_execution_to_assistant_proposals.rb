class AddExternalExecutionToAssistantProposals < ActiveRecord::Migration[8.1]
  def change
    add_column :assistant_proposals, :execution_started_at, :datetime
    add_column :assistant_proposals, :execution_token, :uuid
    add_index :assistant_proposals, :execution_started_at, where: "kind = 8 AND status = 1"
  end
end
