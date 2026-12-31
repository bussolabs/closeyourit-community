# frozen_string_literal: true

class AddMacCheckRecovery < ActiveRecord::Migration[8.1]
  STATUS = <<~SQL.squish
    status IN ('waiting', 'reserved', 'cancelled', 'superseded') OR (status = 'delivered' AND check_device_id IS NOT NULL)
  SQL
  RENEWALS = <<~SQL.squish
    (renewals = 0 AND renewed_at IS NULL AND status <> 'delivered') OR
    (renewals > 0 AND renewed_at IS NOT NULL AND check_device_id IS NOT NULL AND status IN ('reserved', 'delivered'))
  SQL
  EVENT = <<~SQL.squish
    (position > 0 AND kind IN ('approved', 'reserved', 'cancelled', 'superseded')) OR
    (position = 3 AND kind = 'delivered' AND reason IS NOT NULL AND reason IN ('passed', 'failed'))
  SQL

  def change
    add_column :coworkers_assignments, :stop_requested_at, :datetime
    add_column :coworkers_assignments, :recovery_phase, :string

    remove_check_constraint :coworkers_assignments, STATUS, name: "assignment_status"
    add_check_constraint :coworkers_assignments, "(#{STATUS}) OR (status = 'stopped' AND check_device_id IS NOT NULL)", name: "assignment_status"
    remove_check_constraint :coworkers_assignments, RENEWALS, name: "mac_check_renewals"
    add_check_constraint :coworkers_assignments, <<~SQL.squish, name: "mac_check_renewals"
      (#{RENEWALS}) OR (status = 'stopped' AND renewals > 0 AND renewed_at IS NOT NULL)
    SQL
    add_check_constraint :coworkers_assignments, <<~SQL.squish, name: "mac_recovery_state"
      (stop_requested_at IS NULL OR (check_device_id IS NOT NULL AND status IN ('reserved', 'stopped'))) AND
      (recovery_phase IS NULL OR (check_device_id IS NOT NULL AND status IN ('reserved', 'stopped', 'delivered')
        AND recovery_phase IN ('before_effect', 'after_effect', 'uncertain'))) AND
      (status <> 'stopped' OR (stop_requested_at IS NOT NULL AND recovery_phase IS NOT NULL AND recovery_phase <> 'uncertain'))
    SQL
    remove_check_constraint :coworkers_assignment_events, EVENT, name: "assignment_event"
    add_check_constraint :coworkers_assignment_events, <<~SQL.squish, name: "assignment_event"
      (#{EVENT}) OR (position = 3 AND kind = 'stopped' AND reason IS NOT NULL AND reason IN ('before_effect', 'after_effect'))
    SQL

    # Rolling back must not remove a pending stop or the evidence that prevents another execution.
    reversible do |direction|
      direction.down do
        evidence = select_value("SELECT 1 FROM coworkers_assignments WHERE stop_requested_at IS NOT NULL OR recovery_phase IS NOT NULL LIMIT 1")
        raise ActiveRecord::IrreversibleMigration, "Reconcile Mac checks before rollback" if evidence
      end
    end
  end
end
