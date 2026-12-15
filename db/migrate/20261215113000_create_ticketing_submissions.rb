# frozen_string_literal: true

class CreateTicketingSubmissions < ActiveRecord::Migration[8.1]
  def change
    create_table :ticketing_submissions, id: :uuid do |t|
      t.references :organization, type: :uuid, null: false, foreign_key: { on_delete: :cascade }
      t.references :account, type: :uuid, null: false, foreign_key: { on_delete: :cascade }
      t.uuid :request_id, null: false
      t.uuid :resource_id, null: false
      t.string :fingerprint, null: false
      t.timestamps
      t.index %i[organization_id account_id request_id], unique: true, name: "unique_ticketing_submission"
    end
  end
end
