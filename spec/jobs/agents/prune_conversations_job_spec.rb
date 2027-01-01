# frozen_string_literal: true

require "rails_helper"

# CYRA-1512 — the stored conversations outlive the engine by one release and still go after 30 days.
# Rows go in by SQL: nothing here needs an engine class that leaves before the table.
RSpec.describe Agents::PruneConversationsJob do
  let(:organization) { create(:organization) }
  let(:machine) { create(:account, :service) }
  let(:host) do
    insert("agents_hosts", organization_id: organization.id, service_account_id: machine.id, hostname: "mac-mini",
                           fingerprint: "mac-mini", arch: "arm64", platform: "darwin")
  end

  def insert(table, **values)
    connection = ApplicationRecord.connection
    row = { id: SecureRandom.uuid, created_at: Time.current, updated_at: Time.current, **values }
    literals = row.values.map { |value| connection.quote(value) }
    connection.execute("INSERT INTO #{table} (#{row.keys.join(', ')}) VALUES (#{literals.join(', ')})")
    row.fetch(:id)
  end

  def conversation(created_at:)
    workflow = insert("agents_workflows", ticket_id: create(:ticket, organization:).id)
    attempt = insert("agents_attempts", workflow_id: workflow, organization_id: organization.id, host_id: host,
                                        phase: "autopilot", runtime: "claude", external_run_id: SecureRandom.uuid,
                                        idempotency_key: SecureRandom.uuid, started_at: created_at)
    insert("agents_attempt_conversations", attempt_id: attempt, messages: "[]", created_at:)
  end

  it "removes a conversation older than 30 days and keeps a younger one" do
    conversation(created_at: 31.days.ago)
    recent = conversation(created_at: 29.days.ago)

    described_class.perform_now

    expect(Agents::AttemptConversation.pluck(:id)).to eq([ recent ])
  end
end
