# frozen_string_literal: true

# CYRA-1225 — an email notification records when it was handed to the post and which job carries it, so
# Notifications::SettleStuckDeliveriesJob can tell a job still queued or retrying from one that is gone.
# updated_at is no measure: reading the notification moves it. The partial index covers that lookup only.
#
# CONCURRENTLY (+ disable_ddl_transaction!) so notifications keep being written while the index is built.
class AddDeliveryTrackingToAlertingNotifications < ActiveRecord::Migration[8.1]
  disable_ddl_transaction!

  INDEX_NAME = "idx_alerting_notifications_email_in_flight"

  def up
    add_column :alerting_notifications, :delivery_started_at, :datetime, if_not_exists: true
    add_column :alerting_notifications, :delivery_job_id, :string, if_not_exists: true
    # An interrupted CREATE INDEX CONCURRENTLY leaves an INVALID index with this name: drop it first.
    remove_index :alerting_notifications, name: INDEX_NAME, algorithm: :concurrently, if_exists: true
    add_index :alerting_notifications, :delivery_started_at, where: "status = 0 AND via = 1",
              name: INDEX_NAME, algorithm: :concurrently
  end

  def down
    remove_index :alerting_notifications, name: INDEX_NAME, algorithm: :concurrently, if_exists: true
    remove_column :alerting_notifications, :delivery_job_id, if_exists: true
    remove_column :alerting_notifications, :delivery_started_at, if_exists: true
  end
end
