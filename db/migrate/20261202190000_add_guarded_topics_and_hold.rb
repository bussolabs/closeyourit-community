# frozen_string_literal: true

# CYRA-1221 — reserved topics come in two lists. The existing column stays the list a person always decides;
# `supporter_guarded_topics` is the second one, which the supporter may approve with dedicated tests and a longer
# staging soak. `guarded_hold_hours` is the mark the supporter's approval leaves on the work: the extra hours
# are written once, so a setting changed later never shortens a wait already promised.
#
# Nullable, no default, no backfill: a project without the second list and a run without the mark read as before.
class AddGuardedTopicsAndHold < ActiveRecord::Migration[8.1]
  def change
    add_column :projects, :supporter_guarded_topics, :text
    add_column :agents_automator_settings, :supporter_guarded_topics, :text
    add_column :agents_workflows, :guarded_hold_hours, :integer
    add_check_constraint :agents_workflows, "guarded_hold_hours IS NULL OR guarded_hold_hours BETWEEN 1 AND 168",
                         name: "agents_workflows_guarded_hold_hours_range"
  end
end
