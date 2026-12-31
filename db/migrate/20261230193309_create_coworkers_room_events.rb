# frozen_string_literal: true

class CreateCoworkersRoomEvents < ActiveRecord::Migration[8.1]
  def change
    create_table :coworkers_room_events, id: :uuid do |t|
      t.references :message, type: :uuid, null: false, index: { unique: true }, foreign_key: { to_table: :chat_messages, on_delete: :cascade }
      # Historical IDs must not follow a new pairing or a new team membership.
      t.uuid :organization_id, :account_id, :device_id, :team_id, :recipient_id, null: false
      t.string :recipient_identity, :routing, null: false
      t.datetime :arrived_at, :accepted_at, :withdrawn_at
      t.timestamps
      t.index %i[device_id created_at id], where: "accepted_at IS NULL AND withdrawn_at IS NULL", name: "coworker_room_inbox"
      t.check_constraint "routing IN ('lead', 'mention', 'direct')", name: "coworker_room_routing"
      t.check_constraint "accepted_at IS NULL OR (arrived_at IS NOT NULL AND withdrawn_at IS NULL AND accepted_at >= arrived_at)",
                         name: "coworker_room_receipt"
    end

    reversible do |direction|
      direction.down do
        if select_value("SELECT 1 FROM coworkers_room_events LIMIT 1")
          raise ActiveRecord::IrreversibleMigration, "Preserve Mac receipts before rollback"
        end
      end
    end
  end
end
