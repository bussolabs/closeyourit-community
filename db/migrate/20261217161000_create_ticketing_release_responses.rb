# frozen_string_literal: true

class CreateTicketingReleaseResponses < ActiveRecord::Migration[8.1]
  def change
    create_table :ticketing_release_responses, id: :uuid do |t|
      t.references :ticket, type: :uuid, null: false, foreign_key: { to_table: :ticketing_tickets, on_delete: :cascade }
      t.references :account, type: :uuid, null: false, foreign_key: { on_delete: :cascade }
      t.datetime :released_at, null: false
      t.string :answer, null: false
      t.timestamps
      t.index %i[ticket_id released_at account_id], unique: true, name: "unique_ticket_release_response"
    end
  end
end
