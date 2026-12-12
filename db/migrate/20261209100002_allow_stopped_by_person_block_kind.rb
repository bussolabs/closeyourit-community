# frozen_string_literal: true

# CYRA-1134 — a person stopped a machine's work on a ticket: the work stays stopped until someone retries it.
class AllowStoppedByPersonBlockKind < ActiveRecord::Migration[8.1]
  KINDS = %w[attempt_limit agent_blocked candidate_check release_probe held_by_person stopped_by_person
             safety_stop production_approval review_fault staging_deploy revisions_exhausted].freeze

  def up
    remove_check_constraint :agents_workflows, name: "agents_workflows_blocked_kind_valido"
    add_check_constraint :agents_workflows,
                         "blocked_kind IS NULL OR blocked_kind IN (#{KINDS.map { |k| "'#{k}'" }.join(', ')})",
                         name: "agents_workflows_blocked_kind_valido"
  end

  def down
    remove_check_constraint :agents_workflows, name: "agents_workflows_blocked_kind_valido"
    add_check_constraint :agents_workflows,
                         "blocked_kind IS NULL OR blocked_kind IN " \
                         "('attempt_limit', 'agent_blocked', 'candidate_check', 'release_probe', 'held_by_person', " \
                         "'safety_stop', 'production_approval', 'review_fault', 'staging_deploy', 'revisions_exhausted')",
                         name: "agents_workflows_blocked_kind_valido"
  end
end
