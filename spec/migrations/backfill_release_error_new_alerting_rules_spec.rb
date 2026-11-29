# frozen_string_literal: true

require "rails_helper"
require Rails.root.join("db/migrate/20261129190100_backfill_release_error_new_alerting_rules")

# AC-10 of CYRA-1196 — the organizations that already exist get the rule too, once.
RSpec.describe BackfillReleaseErrorNewAlertingRules do
  def run_up = ActiveRecord::Migration.suppress_messages { described_class.new.up }
  def run_down = ActiveRecord::Migration.suppress_messages { described_class.new.down }

  def rules_for(org) = Alerting::Rule.where(organization: org, event_type: :release_error_new)

  it "keeps the raw value of the enum" do
    expect(Alerting::Rule.event_types.fetch("release_error_new")).to eq(described_class::EVENT_TYPE)
  end

  it "installs the enabled org-wide rule on the organizations without it" do
    org = create(:organization)
    rules_for(org).delete_all

    run_up

    expect(rules_for(org).sole).to have_attributes(enabled: true, project_id: nil, environment_id: nil)
  end

  it "is idempotent and leaves a rule configured by hand alone" do
    org = create(:organization)
    rules_for(org).delete_all
    mine = create(:alerting_rule, :disabled, event_type: :release_error_new, organization: org, name: "Mine")

    2.times { run_up }

    expect(rules_for(org).sole).to eq(mine)
  end

  it "takes back only the rows it wrote" do
    org = create(:organization)
    rules_for(org).delete_all
    run_up
    project = create(:project, organization: org)
    scoped = create(:alerting_rule, event_type: :release_error_new, organization: org, project:,
                                    name: described_class::NAME)
    renamed = create(:alerting_rule, event_type: :release_error_new, organization: create(:organization), name: "Mine")

    run_down

    expect(Alerting::Rule.where(event_type: :release_error_new)).to contain_exactly(scoped, renamed)
  end
end
