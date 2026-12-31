# frozen_string_literal: true

class AddCoworkersHierarchy < ActiveRecord::Migration[8.1]
  def change
    add_column :coworkers_teams, :hierarchy_version, :integer, null: false, default: 0

    # Changing a supervisor must not bump the Puck version used in an approved grant.
    create_table :connections_puck_supervisors, id: :uuid do |t|
      t.timestamps
      t.references :puck, type: :uuid, null: false, index: { unique: true }, foreign_key: { to_table: :coworkers_puckies, on_delete: :cascade }
      t.references :supervisor, type: :uuid, null: false, foreign_key: { to_table: :coworkers_puckies }
      t.check_constraint "puck_id <> supervisor_id", name: "puck_supervisor_distinct"
    end

    # The original puck_id remains the only approved executor. The new contact is accountable for follow-up.
    add_reference :coworkers_assignments, :responsible_puck, type: :uuid
    add_column :coworkers_assignments, :reassigned_by_id, :uuid
    add_column :coworkers_assignments, :reassigned_at, :datetime
    add_column :coworkers_assignments, :handoff_reason, :string
    add_check_constraint :coworkers_assignments, <<~SQL.squish, name: "coworkers_assignment_handoff"
      (handoff_reason IS NULL AND responsible_puck_id IS NULL AND reassigned_at IS NULL AND reassigned_by_id IS NULL)
      OR (handoff_reason IS NOT NULL AND reassigned_at IS NOT NULL AND reassigned_by_id IS NOT NULL AND
        ((handoff_reason = 'supervisor' AND responsible_puck_id IS NOT NULL)
          OR (handoff_reason = 'requester' AND responsible_puck_id IS NULL)))
    SQL
  end
end
