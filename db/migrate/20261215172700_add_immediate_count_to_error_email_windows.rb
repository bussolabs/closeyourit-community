# frozen_string_literal: true

class AddImmediateCountToErrorEmailWindows < ActiveRecord::Migration[8.1]
  def change
    # Deleting an error must not return an already consumed email allowance. CYRA-1250
    add_column :alerting_error_email_windows, :immediate_count, :integer, null: false, default: 0
    add_check_constraint :alerting_error_email_windows, "immediate_count BETWEEN 0 AND 10",
                         name: "error_email_windows_allowance"
  end
end
