# frozen_string_literal: true

# CYAG-25 — `server_port_gone` (63) is born after the existing organizations were provisioned, and
# Alerting::Rules::InstallDefaults runs only at creation: without this row a service that stops
# listening would alert nobody. Raw integers so the migration stays valid if the enum evolves.
class BackfillServerPortGoneAlertingRule < ActiveRecord::Migration[8.1]
  EVENT_TYPE = 63
  NAME = "Porta sparita"

  class Organization < ActiveRecord::Base
    self.table_name = "organizations"
  end

  class Rule < ActiveRecord::Base
    self.table_name = "alerting_rules"
  end

  def up
    Rule.reset_column_information
    now = Time.current
    covered = Rule.where(event_type: EVENT_TYPE).distinct.pluck(:organization_id).to_set

    rows = Organization.pluck(:id).reject { |id| covered.include?(id) }.map do |organization_id|
      {
        organization_id: organization_id, event_type: EVENT_TYPE, name: NAME,
        enabled: true, throttle_seconds: 300, unhandled_only: false,
        created_at: now, updated_at: now
      }
    end

    Rule.insert_all(rows) if rows.any?
  end

  # Only the untouched rows this backfill wrote: a rule a person created, renamed or scoped stays.
  def down
    Rule.where(event_type: EVENT_TYPE, name: NAME, project_id: nil, environment_id: nil, created_by_id: nil).delete_all
  end
end
