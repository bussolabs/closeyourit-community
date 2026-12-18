# frozen_string_literal: true

# OpenCode can do the work too, on the machine's own model (CYRA-1443).
class AllowOpencodeAsWorkEngine < ActiveRecord::Migration[8.1]
  CONSTRAINTS = {
    agents_hosts: "agents_hosts_work_engine_valid",
    agents_automator_settings: "agents_automator_settings_work_engine_valid"
  }.freeze

  def up = replace_constraints(%w[claude codex opencode])

  # Rows that work with OpenCode would break the old constraint: they go back to Claude.
  def down
    execute "UPDATE agents_hosts SET work_engine = 'claude' WHERE work_engine = 'opencode'"
    execute "UPDATE agents_automator_settings SET work_engine = 'claude' WHERE work_engine = 'opencode'"
    replace_constraints(%w[claude codex])
  end

  private

  def replace_constraints(engines)
    allowed = engines.map { |engine| "'#{engine}'" }.join(", ")
    CONSTRAINTS.each do |table, name|
      remove_check_constraint table, name: name
      add_check_constraint table, "work_engine IN (#{allowed})", name: name
    end
  end
end
