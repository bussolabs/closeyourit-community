# frozen_string_literal: true

# Where this is on, per project or per project group, the reviewer of a ticket decides on its automated work
# as the CTO does (CYRA-1374).
class AddReviewerCanDecide < ActiveRecord::Migration[8.1]
  def change
    add_column :projects, :reviewer_can_decide, :boolean, null: false, default: false
    add_column :projects_groups, :reviewer_can_decide, :boolean, null: false, default: false
  end
end
