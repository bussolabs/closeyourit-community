# frozen_string_literal: true

module Agents
  # Only the conversations still stored, deleted when their 30 days are over. CYRA-1512
  def self.table_name_prefix = "agents_"
end
