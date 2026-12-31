# frozen_string_literal: true

class AddMacChecksToCoworkers < ActiveRecord::Migration[8.1]
  STATUS = "status IN ('waiting', 'reserved', 'cancelled', 'superseded')"
  EVENT = "position > 0 AND kind IN ('approved', 'reserved', 'cancelled', 'superseded')"

  def change
    # Keep the original device identifier even when the device is no longer paired.
    add_column :coworkers_assignments, :check_device_id, :uuid
    add_column :coworkers_assignments, :renewals, :integer, null: false, default: 0
    add_column :coworkers_assignments, :renewed_at, :datetime
    add_index :coworkers_assignments, %i[check_device_id id], where: "status = 'waiting' AND check_device_id IS NOT NULL",
              name: "pending_mac_checks"

    remove_check_constraint :coworkers_assignments, STATUS, name: "assignment_status"
    add_check_constraint :coworkers_assignments, "(#{STATUS}) OR (status = 'delivered' AND check_device_id IS NOT NULL)",
                         name: "assignment_status"
    add_check_constraint :coworkers_assignments, <<~SQL.squish, name: "mac_check_renewals"
      (renewals = 0 AND renewed_at IS NULL AND status <> 'delivered') OR
      (renewals > 0 AND renewed_at IS NOT NULL AND check_device_id IS NOT NULL AND status IN ('reserved', 'delivered'))
    SQL
    remove_check_constraint :coworkers_assignment_events, EVENT, name: "assignment_event"
    add_check_constraint :coworkers_assignment_events, <<~SQL.squish, name: "assignment_event"
      (#{EVENT}) OR (position = 3 AND kind = 'delivered' AND reason IS NOT NULL AND reason IN ('passed', 'failed'))
    SQL
  end
end
