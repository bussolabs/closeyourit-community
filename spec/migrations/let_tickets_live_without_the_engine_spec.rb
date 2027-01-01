# frozen_string_literal: true

require "rails_helper"
require Rails.root.join("db/migrate/20261231220000_let_tickets_live_without_the_engine")

# CYRA-1512 — the cases about the rows of the engine left with its tables: here is the rest of what it does.
RSpec.describe LetTicketsLiveWithoutTheEngine do
  let(:connection) { ApplicationRecord.connection }
  let(:organization) { create(:organization) }

  def insert(table, **values)
    row = { id: SecureRandom.uuid, created_at: Time.current, updated_at: Time.current, **values }
    literals = row.values.map { |value| connection.quote(value) }
    connection.execute("INSERT INTO #{table} (#{row.keys.join(', ')}) VALUES (#{literals.join(', ')})")
    row.fetch(:id)
  end

  describe "the tables somebody else is using" do
    let(:migration) { described_class.new }

    before { allow(migration).to receive(:sleep) }

    it "never makes a page wait longer than the limit" do
      limit = nil
      migration.send(:stepping_aside) { limit = connection.select_value("SHOW lock_timeout") }

      expect(limit).to eq(described_class::LOCK_TIMEOUT)
    end

    it "steps aside and tries again" do
      tries = 0
      migration.send(:stepping_aside) do
        tries += 1
        raise ActiveRecord::LockWaitTimeout, "busy" if tries == 1
        raise ActiveRecord::Deadlocked, "busy" if tries == 2
      end

      expect(tries).to eq(3)
      expect(migration).to have_received(:sleep).twice
    end

    it "gives up after the last try, and leaves the release to fail" do
      stub_const("#{described_class}::TRIES", 2)

      expect { migration.send(:stepping_aside) { raise ActiveRecord::LockWaitTimeout, "busy" } }
        .to raise_error(ActiveRecord::LockWaitTimeout)
      expect(migration).to have_received(:sleep).once
    end
  end

  # An assessment parked while the AI was away is run again every hour, and its job no longer exists.
  describe "the parked assessments" do
    def parked(job_class)
      Ai::WorkItem.create!(identity: job_class, job_id: SecureRandom.uuid, state: "retrying", payload: { "job_class" => job_class })
    end

    it "deletes them and nothing else" do
      assessment = parked("Ticketing::EvaluateAgentEligibilityJob")
      note = parked("Wikitech::GenerateJob")

      ActiveRecord::Migration.suppress_messages { described_class.new.send(:delete_parked_assessments) }

      expect(Ai::WorkItem.where(id: [ assessment.id, note.id ])).to contain_exactly(note)
    end
  end

  describe "the permissions over the machines" do
    it "deletes the rows of agents.view and agents.manage and nothing else" do
      role = create(:role, organization:)
      account = create(:account)
      %w[agents.view agents.manage tickets.edit].each do |permission_key|
        insert("authorization_role_permissions", role_id: role.id, permission_key:)
        insert("authorization_account_permissions", account_id: account.id, organization_id: organization.id,
                                                    permission_key:, effect: 1)
      end

      ActiveRecord::Migration.suppress_messages { described_class.new.send(:delete_engine_permissions) }

      expect(Authorization::RolePermission.where(role:).pluck(:permission_key)).to eq(%w[tickets.edit])
      expect(Authorization::AccountPermission.where(account:).pluck(:permission_key)).to eq(%w[tickets.edit])
    end
  end
end
