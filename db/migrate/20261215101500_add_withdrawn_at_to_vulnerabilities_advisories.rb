# frozen_string_literal: true

class AddWithdrawnAtToVulnerabilitiesAdvisories < ActiveRecord::Migration[8.1]
  def change
    add_column :vulnerabilities_advisories, :withdrawn_at, :datetime
  end
end
