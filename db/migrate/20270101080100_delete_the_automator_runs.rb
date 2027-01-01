# frozen_string_literal: true

# CYRA-1512 — the old runs of the Automator go for good: its 27 tables, three tables of the tickets only it used,
# its columns and the rows that still name it. Irreversible: approved by Alessio on 2026-12-31.
# The previous release reads none of it and keeps answering while this runs: every step commits on its own and
# can be repeated. A run that stops half way starts again and skips what is done.
class DeleteTheAutomatorRuns < ActiveRecord::Migration[8.1]
  disable_ddl_transaction!

  # About a hundred short locks on the busiest tables, one at a time, and a job that waits for the AI can hold one for
  # minutes. The site comes first: a step gives up after LOCK_TIMEOUT, leaves the tables free for PAUSE seconds and
  # starts again. Under deadlock_timeout (1 s), so the request of a person is never the one that fails.
  LOCK_TIMEOUT = "500ms"
  PAUSE = 2
  TRIES = 200

  TABLES = %i[
    agents_attempt_conversations agents_conflict_checks agents_review_comments agents_supporter_decisions
    agents_pull_request_operations agents_release_assignments agents_workflow_probes agents_delivery_candidates
    agents_clarifications agents_plans agents_attempts agents_workflows
    agents_council_proposals agents_council_runs agents_ticket_queue_deferrals agents_leases agents_leases_tombstones
    agents_limit_reservations agents_limit_usages agents_limit_policies
    agents_host_tokens agents_tokens agents_hosts agents_automator_settings
    agents_skill_release_pins agents_skill_releases agents_skill_bundles
    ticketing_work_context_snapshots ticketing_review_notes ticketing_release_responses
  ].freeze

  # All in ignored_columns since the previous release. Their indexes and checks go with them.
  COLUMNS = {
    projects: %i[supporter_enabled supporter_reserved_topics supporter_guarded_topics council_enabled
                 production_approval_required auto_go_ahead_enabled reviewer_can_decide],
    projects_groups: %i[council_enabled production_approval_required reviewer_can_decide],
    settings_global: %i[production_hold_hours ai_agent_gate_enabled],
    github_repositories: %i[release_probe registry package_name],
    knowledge_pages: %i[source_attempt_id],
    ticketing_questions: %i[round_id],
    ticketing_tickets: %i[agent_eligibility_checksum agent_eligibility_evaluated_at agent_eligibility_advice
                          agent_eligibility_advice_reason]
  }.freeze

  # The four alerts of the machines, as each table stores them. Their numbers are never used again.
  ALERTS = %w[agents_stalled agents_host_failing agents_host_stale release_error_new].freeze
  RULE_EVENTS = [ 20, 22, 31, 61 ].freeze
  NOTIFICATION_EVENTS = [ 37, 39, 48, 86 ].freeze

  PROJECT_SETTINGS = %w[
    production_hold_hours delivery_scope_check triage_risk_floor staging_deploy_proof production_watch strict_caps
    fast_lane scripted_release light_phase_engine browser_proof_go_ahead tester
  ].freeze

  # Two filters of the ticket list that left with the runs: the saved views of the people stay, without them.
  TICKET_FILTERS = %w[agent_eligibility workflow].freeze

  # The route comes first, the only step the data can refuse: nothing is deleted if a ticket is still on that one.
  # The tables come last: until then the previous release misses nothing.
  STEPS = %i[take_the_automator_off_the_ticket_routes delete_files delete_alerts delete_what_the_previous_switch_left
             delete_settings drop_columns drop_foreign_keys drop_tables].freeze

  def up
    execute "SET lock_timeout = '#{LOCK_TIMEOUT}'"
    STEPS.each { |step| stepping_aside { send(step) } }
    execute "RESET lock_timeout"
  end

  def down
    raise ActiveRecord::IrreversibleMigration
  end

  private

  def stepping_aside
    tries ||= 0
    tries += 1
    yield
  rescue ActiveRecord::LockWaitTimeout, ActiveRecord::Deadlocked
    raise if tries >= TRIES

    say "the tables are busy, trying again in #{PAUSE} seconds"
    sleep PAUSE
    retry
  end

  def take_the_automator_off_the_ticket_routes
    execute <<~SQL.squish
      ALTER TABLE ticketing_tickets
        DROP CONSTRAINT IF EXISTS ticket_execution_route,
        ADD CONSTRAINT ticket_execution_route CHECK (
          ((execution_destination = 'legacy' AND execution_version = 0 AND execution_proposal_id IS NULL)
            OR ((execution_destination = 'manual' OR execution_destination = 'puckies')
                AND execution_version > 0 AND execution_proposal_id IS NOT NULL))
          AND ((execution_claim_id IS NULL AND execution_claim_until IS NULL)
            OR (execution_destination = 'puckies'
                AND execution_claim_id IS NOT NULL AND execution_claim_until IS NOT NULL)))
    SQL
  end

  # The attachment goes by SQL: destroying it would load its record, whose class is gone.
  def delete_files
    blob_ids = select_values("SELECT DISTINCT blob_id FROM active_storage_attachments WHERE record_type LIKE 'Agents::%'")
    execute "DELETE FROM active_storage_attachments WHERE record_type LIKE 'Agents::%'"
    ActiveStorage::Blob.where(id: blob_ids).find_each(&:purge_later)
  end

  def delete_alerts
    rules = "SELECT id FROM alerting_rules WHERE event_type IN (#{RULE_EVENTS.join(', ')})"
    execute "DELETE FROM alerting_slack_messages WHERE event_type IN (#{list(ALERTS)})"
    execute "DELETE FROM alerting_notifications WHERE event_type IN (#{NOTIFICATION_EVENTS.join(', ')})"
    # A rule that once watched another event keeps those notifications alive: without it each needs its own key. CYRA-1213
    execute "UPDATE alerting_notifications SET dedup_key = 'detached-notification:' || id WHERE rule_id IN (#{rules})"
    execute "DELETE FROM alerting_rule_host_exclusions WHERE rule_id IN (#{rules})"
    execute "DELETE FROM alerting_rules WHERE id IN (#{rules})"
  end

  # 0.304.0 was still running when the previous migration deleted these: what it wrote after that goes now.
  def delete_what_the_previous_switch_left
    %w[authorization_role_permissions authorization_account_permissions].each do |table|
      execute "DELETE FROM #{table} WHERE permission_key IN ('agents.view', 'agents.manage')"
    end
    execute "DELETE FROM ai_work_items WHERE payload ->> 'job_class' = 'Ticketing::EvaluateAgentEligibilityJob'"
  end

  def delete_settings
    strip "projects", "preferences", PROJECT_SETTINGS
    strip "organizations", "preferences", %w[production_hold_hours]
    strip "alerting_preferences", "email_cadences", ALERTS
    strip "alerting_preferences", "telegram_cadences", ALERTS
    strip "saved_views", "filters", TICKET_FILTERS, only: "resource_type = 'tickets'"
  end

  def strip(table, column, keys, only: "TRUE")
    execute "UPDATE #{table} SET #{column} = #{column} - ARRAY[#{list(keys)}] WHERE #{only} AND #{column} ?| ARRAY[#{list(keys)}]"
  end

  def drop_columns
    COLUMNS.each do |table, columns|
      columns.each { |column| remove_column table, column, if_exists: true }
    end
  end

  # One at a time locks one table outside the engine at a time: dropping the tables with their keys on would lock
  # accounts, organizations, projects and tickets together. First the keys that refuse a delete: with those left and
  # the cascades gone, nobody could delete a ticket while this steps aside.
  def drop_foreign_keys
    keys = TABLES.select { |table| table_exists?(table) }.flat_map { |table| foreign_keys(table) }
    passing, refusing = keys.partition { |key| %i[cascade nullify].include?(key.on_delete) }
    (refusing + passing).each { |key| remove_foreign_key key.from_table, name: key.name }
  end

  # Without keys they touch no other table.
  def drop_tables
    drop_table(*TABLES, if_exists: true)
  end

  def list(names) = names.map { |name| "'#{name}'" }.join(", ")
end
