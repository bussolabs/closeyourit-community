# frozen_string_literal: true

class AddStatusResponseToCoworkersRoomEvents < ActiveRecord::Migration[8.1]
  def change
    change_table :coworkers_room_events, bulk: true do |t|
      t.string :action, :reply
      t.datetime :observed_at
    end
    add_check_constraint :coworkers_room_events, <<~SQL.squish, name: "coworker_room_status", validate: false
      (action IS NULL AND reply IS NULL AND observed_at IS NULL)
      OR (action IS NOT NULL AND action = 'status_v1' AND (
        (accepted_at IS NULL AND reply IS NULL AND observed_at IS NULL)
        OR (accepted_at IS NOT NULL AND observed_at IS NOT NULL AND observed_at <= accepted_at
            AND reply IS NOT NULL AND reply IN ('reading', 'standing_by', 'paused'))
      ))
    SQL
    validate_check_constraint :coworkers_room_events, name: "coworker_room_status"

    reversible do |direction|
      direction.down do
        if select_value("SELECT 1 FROM coworkers_room_events WHERE action IS NOT NULL LIMIT 1")
          raise ActiveRecord::IrreversibleMigration, "Preserve structured Mac replies before rollback"
        end
      end
    end
  end
end
