# frozen_string_literal: true

class CreateCoworkersRoomFiles < ActiveRecord::Migration[8.1]
  def change
    # Never nullify these historical identifiers. A removed ticket must not become an ordinary message.
    add_column :chat_messages, :coworker_ticket_id, :uuid
    add_column :chat_messages, :coworker_project_id, :uuid
    add_column :chat_messages, :coworker_link_id, :uuid
    add_check_constraint :chat_messages, <<~SQL.squish, name: "coworker_message_ticket", validate: false
      (coworker_ticket_id IS NULL AND coworker_project_id IS NULL AND coworker_link_id IS NULL)
      OR (coworker_ticket_id IS NOT NULL AND coworker_project_id IS NOT NULL)
    SQL
    validate_check_constraint :chat_messages, name: "coworker_message_ticket"

    # Pilot only. Keep the private payload and message in one commit, outside public blob routes.
    create_table :coworkers_room_files, id: :uuid do |t|
      t.references :message, type: :uuid, null: false, index: false, foreign_key: { to_table: :chat_messages, on_delete: :cascade }
      t.integer :position, null: false
      t.string :filename, null: false
      t.string :content_type, null: false
      t.integer :byte_size, null: false
      t.string :digest, null: false
      t.binary :payload, null: false
      t.timestamps
      t.index %i[message_id position], unique: true
      t.check_constraint "position BETWEEN 0 AND 5", name: "coworker_file_position"
      t.check_constraint "byte_size BETWEEN 1 AND 20971520 AND octet_length(payload) = byte_size", name: "coworker_file_size"
    end

    reversible do |direction|
      direction.down do
        # A rollback must not turn a restricted message into an ordinary conversation post.
        files = select_value("SELECT 1 FROM coworkers_room_files LIMIT 1")
        tickets = select_value("SELECT 1 FROM chat_messages WHERE coworker_ticket_id IS NOT NULL LIMIT 1")
        raise ActiveRecord::IrreversibleMigration, "Preserve private files and ticket access before rollback" if files || tickets
      end
    end
  end
end
