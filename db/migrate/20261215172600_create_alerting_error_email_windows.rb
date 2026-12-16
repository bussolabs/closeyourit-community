# frozen_string_literal: true

class CreateAlertingErrorEmailWindows < ActiveRecord::Migration[8.1]
  def change
    create_table :alerting_error_email_windows, id: :uuid do |t|
      t.uuid :rule_id, null: false
      t.uuid :account_id, null: false
      t.datetime :expires_at, null: false
      t.datetime :closed_at
      t.timestamps
    end
    add_index :alerting_error_email_windows, %i[rule_id account_id expires_at], unique: true,
              name: "index_error_email_windows_identity"
    add_index :alerting_error_email_windows, :expires_at
    add_foreign_key :alerting_error_email_windows, :alerting_rules, column: :rule_id, on_delete: :cascade
    add_foreign_key :alerting_error_email_windows, :accounts, on_delete: :cascade

    create_table :alerting_error_email_entries, id: :uuid do |t|
      t.uuid :window_id, null: false
      t.uuid :group_id, null: false
      t.boolean :immediate, null: false
      t.timestamps
    end
    add_index :alerting_error_email_entries, %i[window_id group_id], unique: true,
              name: "index_error_email_entries_identity"
    add_foreign_key :alerting_error_email_entries, :alerting_error_email_windows, column: :window_id, on_delete: :cascade
    add_foreign_key :alerting_error_email_entries, :errors_groups, column: :group_id, on_delete: :cascade
  end
end
