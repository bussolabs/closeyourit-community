# frozen_string_literal: true

class CreateCoworkersRooms < ActiveRecord::Migration[8.1]
  def change
    create_table :coworkers_rooms, id: :uuid do |t|
      t.references :organization, type: :uuid, null: false, foreign_key: { on_delete: :cascade }
      t.string :identity, null: false
      t.string :kind, null: false
      # Historical IDs are never reassigned when a person leaves or a role changes.
      t.uuid :membership_id
      t.uuid :puck_id
      t.uuid :team_id
      t.timestamps
      t.index %i[organization_id identity], unique: true
      t.check_constraint <<~SQL.squish, name: "coworker_room_recipient"
        (kind = 'director' AND membership_id IS NOT NULL AND team_id IS NULL AND puck_id IS NULL) OR
        (kind = 'puck' AND membership_id IS NOT NULL AND puck_id IS NOT NULL) OR
        (kind = 'team' AND membership_id IS NULL AND team_id IS NOT NULL AND puck_id IS NULL)
      SQL
    end

    create_table :connections_coworker_favorites, id: :uuid do |t|
      t.references :membership, type: :uuid, null: false, foreign_key: { to_table: :connections_memberships, on_delete: :cascade }
      t.references :room, type: :uuid, null: false, foreign_key: { to_table: :coworkers_rooms, on_delete: :cascade }
      t.references :team_membership, type: :uuid, foreign_key: { to_table: :connections_coworker_memberships, on_delete: :cascade }
      t.timestamps
      t.index %i[membership_id room_id], unique: true
    end

    # Each team post belongs to the memberships present at send time. Rejoining gets a new identity.
    create_table :connections_coworker_recipients, id: :uuid do |t|
      t.references :message, type: :uuid, null: false, foreign_key: { to_table: :chat_messages, on_delete: :cascade }
      t.references :team_membership, type: :uuid, null: false,
                    foreign_key: { to_table: :connections_coworker_memberships, on_delete: :cascade }
      t.index %i[team_membership_id message_id], unique: true, name: "one_copy_per_coworker_membership"
    end

    add_column :chat_messages, :puck_author_id, :uuid
    add_check_constraint :chat_messages, "puck_author_id IS NULL OR author_id IS NULL",
                         name: "one_chat_author", validate: false
    validate_check_constraint :chat_messages, name: "one_chat_author"
  end
end
