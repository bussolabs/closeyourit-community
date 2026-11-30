# frozen_string_literal: true

# CYRA-1331 — a release number outlives its run and its ticket. It names a version forever (CYRA-621), so
# destroying the run (a restart, a deleted ticket) empties the link instead of refusing: the number stays,
# kept by its ticket, or only by its project once the ticket is gone too. The ticket link is filled for the
# numbers already given, from the run of each one.
class DetachReleaseAssignmentsFromWorkflow < ActiveRecord::Migration[8.1]
  def up
    add_reference :agents_release_assignments, :ticket, type: :uuid, index: true
    execute <<~SQL.squish
      UPDATE agents_release_assignments
         SET ticket_id = agents_workflows.ticket_id
        FROM agents_workflows
       WHERE agents_workflows.id = agents_release_assignments.workflow_id
    SQL
    add_foreign_key :agents_release_assignments, :ticketing_tickets, column: :ticket_id, on_delete: :nullify

    change_column_null :agents_release_assignments, :workflow_id, true
    remove_foreign_key :agents_release_assignments, :agents_workflows, column: :workflow_id
    add_foreign_key :agents_release_assignments, :agents_workflows, column: :workflow_id, on_delete: :nullify
  end

  # A number without its run cannot go back under a mandatory link, and deleting it would free a published
  # name: going back is refused while one exists.
  def down
    if select_value("SELECT 1 FROM agents_release_assignments WHERE workflow_id IS NULL LIMIT 1")
      raise ActiveRecord::IrreversibleMigration, "Release numbers without their run exist: they cannot be relinked"
    end

    remove_foreign_key :agents_release_assignments, :agents_workflows, column: :workflow_id
    add_foreign_key :agents_release_assignments, :agents_workflows, column: :workflow_id
    change_column_null :agents_release_assignments, :workflow_id, false

    remove_reference :agents_release_assignments, :ticket, foreign_key: { to_table: :ticketing_tickets }
  end
end
