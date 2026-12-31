# frozen_string_literal: true

class CreateCoworkersDelegations < ActiveRecord::Migration[8.1]
  def change
    create_table :coworkers_delegations, id: :uuid do |t|
      t.references :assignment, type: :uuid, null: false, index: { unique: true },
                   foreign_key: { to_table: :coworkers_assignments, on_delete: :cascade }
      # Retain the approved handoff even if the request or the role is subsequently removed.
      t.uuid :room_event_id, null: false, index: { unique: true }
      t.uuid :team_id, :leader_id, :puck_id, null: false
      t.datetime :started_at, :offered_at, :offered_until, :delegated_at, :resumed_at
      t.integer :offers, null: false, default: 0
      t.uuid :attempt_id
      t.jsonb :proof
      t.timestamps
      t.check_constraint "leader_id <> puck_id", name: "delegation_distinct_roles"
      t.check_constraint <<~SQL.squish, name: "delegation_offer"
        (offers = 0 AND started_at IS NULL AND offered_at IS NULL AND offered_until IS NULL) OR
        (offers > 0 AND started_at IS NOT NULL AND offered_at IS NOT NULL AND offered_until IS NOT NULL AND
         started_at <= offered_at AND offered_at < offered_until)
      SQL
      t.check_constraint <<~SQL.squish, name: "delegation_transfer"
        (delegated_at IS NULL AND attempt_id IS NULL) OR
        (delegated_at IS NOT NULL AND attempt_id IS NOT NULL AND offers > 0 AND
         delegated_at >= offered_at AND delegated_at < offered_until)
      SQL
      t.check_constraint <<~SQL.squish, name: "delegation_return"
        (resumed_at IS NULL AND proof IS NULL) OR
        (resumed_at IS NOT NULL AND delegated_at IS NOT NULL AND resumed_at >= delegated_at AND
         proof IS NOT NULL AND jsonb_typeof(proof) = 'object')
      SQL
    end
    reversible do |direction|
      direction.down do
        if select_value("SELECT 1 FROM coworkers_delegations LIMIT 1")
          raise ActiveRecord::IrreversibleMigration, "Preserve delegated work before rollback"
        end
      end
    end
  end
end
