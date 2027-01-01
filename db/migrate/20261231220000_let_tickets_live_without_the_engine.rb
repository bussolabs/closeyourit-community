# frozen_string_literal: true

# CYRA-1512 — the Automator engine goes, its tables stay one release longer. Its models cleared their rows in
# Ruby before a delete: from here the database does it, so a ticket, a repository, a project, an organization
# and an account can still be deleted.
#
# The site keeps working meanwhile, and the foreign keys need accounts, organizations and tickets for themselves.
# A job that waits for the AI, or the nightly backup, can hold them for minutes, and every page would queue behind
# the release: each try gives up after LOCK_TIMEOUT, leaves the tables free for PAUSE seconds and starts again.
class LetTicketsLiveWithoutTheEngine < ActiveRecord::Migration[8.1]
  disable_ddl_transaction!

  LOCK_TIMEOUT = "5s"
  PAUSE = 5
  TRIES = 60

  # Table, column, parent, and what happens to the row when the parent goes.
  RELAXED_KEYS = [
    [ :agents_delivery_candidates, :workflow_id, :agents_workflows, :cascade ],
    [ :agents_delivery_candidates, :attempt_id, :agents_attempts, :cascade ],
    [ :agents_delivery_candidates, :repository_id, :github_repositories, :nullify ],
    [ :agents_workflow_probes, :workflow_id, :agents_workflows, :cascade ],
    [ :agents_release_assignments, :github_repository_id, :github_repositories, :cascade ],
    [ :agents_skill_release_pins, :organization_id, :organizations, :cascade ],
    [ :agents_attempts, :service_account_id, :accounts, :nullify ]
  ].freeze

  SUBJECT_TABLES = %w[alerting_notifications alerting_slack_messages activity_events].freeze

  # What the release proof asked of a repository. Nobody can choose a proof any more, and its column stays one
  # release longer: these would refuse a change of environment or of package.
  RELEASE_PROOF_RULES = %w[github_repositories_deploy_smoke_needs_production github_repositories_publish_needs_registry].freeze

  # The rows first: the foreign keys lock accounts and organizations until the end.
  def up
    stepping_aside do
      point_subjects_at_records_that_load
      delete_engine_permissions
      delete_parked_assessments
      create_ticketing_leases

      RELAXED_KEYS.each do |table, column, parent, on_delete|
        remove_foreign_key table, parent, column: column
        add_foreign_key table, parent, column: column, on_delete: on_delete
      end
      RELEASE_PROOF_RULES.each { |name| remove_check_constraint :github_repositories, name: name }
    end
  end

  def down
    raise ActiveRecord::IrreversibleMigration
  end

  private

  # All or nothing at every try: a refused lock undoes what the same try had already changed.
  def stepping_aside
    tries = 0
    begin
      tries += 1
      connection.transaction(requires_new: true) do
        execute "SET LOCAL lock_timeout = '#{LOCK_TIMEOUT}'"
        yield
      end
    rescue ActiveRecord::LockWaitTimeout, ActiveRecord::Deadlocked
      raise if tries >= TRIES

      sleep PAUSE
      retry
    end
  end

  # Loading a subject whose class is gone would raise, and the column cannot be empty: a workflow becomes its
  # ticket, the page it already opened; a machine, or a workflow already deleted, becomes the organization.
  def point_subjects_at_records_that_load
    SUBJECT_TABLES.each do |table|
      execute <<~SQL.squish
        UPDATE #{table} SET subject_type = 'Ticketing::Ticket', subject_id = agents_workflows.ticket_id
          FROM agents_workflows
         WHERE subject_type = 'Agents::Workflow' AND subject_id = agents_workflows.id
      SQL
      execute <<~SQL.squish
        UPDATE #{table} SET subject_type = 'Organizations::Organization', subject_id = organization_id
         WHERE subject_type LIKE 'Agents::%'
      SQL
    end
  end

  def delete_engine_permissions
    %w[authorization_role_permissions authorization_account_permissions].each do |table|
      execute "DELETE FROM #{table} WHERE permission_key IN ('agents.view', 'agents.manage')"
    end
  end

  # Assessments put aside while the AI was away: their job goes, and every hour they would fail again.
  def delete_parked_assessments
    execute "DELETE FROM ai_work_items WHERE payload ->> 'job_class' = 'Ticketing::EvaluateAgentEligibilityJob'"
  end

  # Who took charge of a ticket, and until when: one row per ticket, an expired one counts for nothing.
  def create_ticketing_leases
    create_table :ticketing_leases, id: :uuid do |t|
      t.timestamps
      t.references :ticket, type: :uuid, null: false, index: { unique: true },
                            foreign_key: { to_table: :ticketing_tickets, on_delete: :cascade }
      t.references :account, type: :uuid, null: false, foreign_key: { on_delete: :cascade }
      t.string :run_id, null: false
      t.datetime :expires_at, null: false
    end
  end
end
