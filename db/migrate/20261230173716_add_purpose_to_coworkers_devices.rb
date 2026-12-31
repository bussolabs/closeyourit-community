class AddPurposeToCoworkersDevices < ActiveRecord::Migration[8.1]
  def change
    add_column :coworkers_devices, :purpose, :string, null: false, default: "terminal"
    add_check_constraint :coworkers_devices, "purpose IN ('terminal', 'mac')", name: "coworkers_device_purpose"
    add_index :coworkers_devices, :organization_id, unique: true,
              where: "purpose = 'mac' AND revoked_at IS NULL", name: "one_active_mac_per_organization"
  end
end
