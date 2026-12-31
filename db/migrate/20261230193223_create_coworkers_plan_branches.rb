# frozen_string_literal: true

class CreateCoworkersPlanBranches < ActiveRecord::Migration[8.1]
  def change
    create_table :coworkers_plan_branches, id: :uuid do |t|
      t.references :organization, type: :uuid, null: false, foreign_key: { on_delete: :cascade }
      # Preserve the exact decision even after removal of a ticket, proposal or conversation.
      t.uuid :account_id, :device_id, :run_id, :project_id, :ticket_id, :proposal_id, null: false
      t.integer :version, null: false
      t.jsonb :terms, null: false
      t.string :fingerprint, null: false
      t.datetime :expires_at, null: false
      t.string :status, null: false
      t.string :decision_source, :revocation_source
      t.datetime :decided_at, :revoked_at
      t.timestamps
      t.index :proposal_id, unique: true
      t.index %i[ticket_id version], unique: true
      t.index %i[account_id ticket_id], unique: true, where: "status = 'pending'", name: "one_pending_plan_per_author_ticket"
      t.index %i[device_id status created_at], name: "plans_by_device"
      t.check_constraint "version > 0 AND jsonb_typeof(terms) = 'object' AND length(fingerprint) = 64", name: "plan_branch_snapshot"
      t.check_constraint <<~SQL.squish, name: "plan_branch_decision"
        (status IN ('pending', 'superseded') AND decided_at IS NULL AND decision_source IS NULL) OR
        (status IN ('approved', 'rejected', 'revision_requested', 'revoked') AND decided_at IS NOT NULL AND
          decision_source IS NOT NULL AND decision_source IN ('web', 'mac'))
      SQL
      t.check_constraint <<~SQL.squish, name: "plan_branch_revocation"
        (status = 'revoked' AND revoked_at IS NOT NULL AND revocation_source IS NOT NULL AND revocation_source IN ('web', 'mac')) OR
        (status <> 'revoked' AND revoked_at IS NULL AND revocation_source IS NULL)
      SQL
    end
    reversible do |direction|
      direction.down do
        if select_value("SELECT 1 FROM coworkers_plan_branches LIMIT 1")
          raise ActiveRecord::IrreversibleMigration, "Preserve plan decisions before rollback"
        end
      end
    end
  end
end
