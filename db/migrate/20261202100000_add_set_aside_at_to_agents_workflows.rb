# frozen_string_literal: true

# CYRA-1382 — when the server set this run aside after its attempts ran out twice
# (Agents::Workflows::ExhaustedBudget). Until now the mark was a closed run with no author and a fixed
# reason head: closing it made it vanish from the approvals queue, which only reads open runs. The run
# now stays open and stopped, and this column is what tells it apart from any other stop.
#
# A plan whose revisions ran out twice was never stopped, so the set-aside stops it with a kind of its
# own, `revisions_exhausted`: told as `attempt_limit` it would count attempts that are not what ran out.
#
# Nullable, no default, no backfill: the runs set aside before this keep the old mark, read as before.
class AddSetAsideAtToAgentsWorkflows < ActiveRecord::Migration[8.1]
  KINDS = "'attempt_limit', 'agent_blocked', 'candidate_check', 'release_probe', 'held_by_person', " \
          "'safety_stop', 'production_approval', 'review_fault', 'staging_deploy'"

  def up
    add_column :agents_workflows, :set_aside_at, :datetime
    remove_check_constraint :agents_workflows, name: "agents_workflows_blocked_kind_valido"
    add_check_constraint :agents_workflows,
                         "blocked_kind IS NULL OR blocked_kind IN (#{KINDS}, 'revisions_exhausted')",
                         name: "agents_workflows_blocked_kind_valido"
  end

  def down
    remove_check_constraint :agents_workflows, name: "agents_workflows_blocked_kind_valido"
    add_check_constraint :agents_workflows, "blocked_kind IS NULL OR blocked_kind IN (#{KINDS})",
                         name: "agents_workflows_blocked_kind_valido"
    remove_column :agents_workflows, :set_aside_at
  end
end
