# frozen_string_literal: true

# CYRA-1512 — the Automation area is gone: datasets, morning summaries, live steps and the keys lent to the
# machines. The previous release stopped using these tables and columns. The rows elsewhere that name a
# dataset go first: their class no longer exists, so loading one would raise.
class DropAutomationAreaTables < ActiveRecord::Migration[8.1]
  # Children before parents.
  TABLES = %i[
    datasets_predictions datasets_cells datasets_trainings datasets_rows datasets_columns datasets_datasets
    agents_daily_summary_lines agents_daily_summaries agents_attempt_live_events
    agents_claude_credentials agents_openrouter_credentials
  ].freeze

  # dataset_training_completed and dataset_training_failed, as each table stores them.
  RULE_EVENTS = [ 29, 30 ].freeze
  NOTIFICATION_EVENTS = [ 46, 47 ].freeze

  def up
    delete_dataset_photos
    execute "DELETE FROM alerting_slack_messages WHERE subject_type LIKE 'Datasets::%'"
    execute "DELETE FROM alerting_notifications WHERE subject_type LIKE 'Datasets::%' OR event_type IN (#{NOTIFICATION_EVENTS.join(', ')})"
    execute "DELETE FROM alerting_rule_host_exclusions WHERE rule_id IN (SELECT id FROM alerting_rules WHERE event_type IN (#{RULE_EVENTS.join(', ')}))"
    execute "DELETE FROM alerting_rules WHERE event_type IN (#{RULE_EVENTS.join(', ')})"
    execute "DELETE FROM activity_events WHERE subject_type LIKE 'Datasets::%'"
    execute "DELETE FROM authorization_role_permissions WHERE permission_key LIKE 'datasets.%'"
    execute "DELETE FROM authorization_account_permissions WHERE permission_key LIKE 'datasets.%'"

    TABLES.each { |table| drop_table table }
    remove_column :projects, :automator_live_code_enabled
    remove_column :settings_global, :ai_dataset_predictions_enabled
  end

  def down
    raise ActiveRecord::IrreversibleMigration
  end

  private

  # The attachment goes by SQL: destroying it would load its record, whose class is gone.
  def delete_dataset_photos
    blob_ids = select_values("SELECT DISTINCT blob_id FROM active_storage_attachments WHERE record_type LIKE 'Datasets::%'")
    execute "DELETE FROM active_storage_attachments WHERE record_type LIKE 'Datasets::%'"
    ActiveStorage::Blob.where(id: blob_ids).find_each(&:purge_later)
  end
end
