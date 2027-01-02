# frozen_string_literal: true

# A colleague answers the person and can pass the same message to its lead, once (CYRA-1515).
class LetCoworkersPassAMessageToTheirLead < ActiveRecord::Migration[8.1]
  def change
    add_column :coworkers_turns, :passed_by_id, :uuid
    remove_index :coworkers_turns, :message_id, unique: true
    add_index :coworkers_turns, :message_id, unique: true, where: "passed_by_id IS NULL", name: "first_message_turn"
    add_index :coworkers_turns, :message_id, unique: true, where: "passed_by_id IS NOT NULL", name: "passed_message_turn"
  end
end
