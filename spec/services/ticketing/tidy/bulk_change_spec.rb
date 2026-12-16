# frozen_string_literal: true

require "rails_helper"

# CYRA-1149 — bulk close, set aside and move through the single-change services, one ticket at a
# time, with each ticket as it was before written down for the undo.
RSpec.describe Ticketing::Tidy::BulkChange do
  let(:organization) { create(:organization) }
  let(:project) { create(:project, organization:) }
  let(:actor) { create(:account).tap { |account| create(:membership, account:, organization:, role: :owner) } }
  let!(:resolved) { create(:ticket_status, :done, organization:, code: "resolved", position: 3) }
  let!(:closed) { create(:ticket_status, :done, organization:, code: "closed", label: "Closed", position: 4) }
  let(:allow_all) { ->(_ticket) { true } }

  def ticket(**attributes)
    create(:ticket, organization:, project:, **attributes)
  end

  def bulk_change(ids, kind:, allowed: allow_all, tickets: Ticketing::Ticket.where(project_id: project.id), milestone_id: nil)
    described_class.call(organization:, actor:, tickets:, ticket_ids: ids, kind:, allowed:, milestone_id:)
  end

  it "keeps a ticket from another organization unchanged even with a broad scope" do
    foreign = create(:ticket, organization: create(:organization))
    original_status = foreign.status_id

    outcome = bulk_change([ foreign.id ], kind: "close", tickets: Ticketing::Ticket.all).value

    expect(outcome.skipped).to eq(1)
    expect(foreign.reload.status_id).to eq(original_status)
  end

  it "closes every selected ticket as done and writes each one as it was before" do
    tickets = Array.new(3) { ticket }
    before = tickets.to_h { |record| [ record.id, record.status_id ] }

    outcome = bulk_change(tickets.map(&:id), kind: "close").value

    expect(outcome.changed).to eq(3)
    expect(tickets.map { |record| record.reload.status }).to all(eq(resolved))
    expect(outcome.action).to have_attributes(kind: "close", actor:, organization:)
    expect(outcome.action.entries.to_h { |entry| [ entry["ticket_id"], entry["from_status_id"] ] }).to eq(before)
    expect(outcome.action.entries.map { |entry| entry["to_status_id"] }.uniq).to eq([ resolved.id ])
  end

  it "sets aside as closed, not done" do
    record = ticket

    bulk_change([ record.id ], kind: "set_aside")

    expect(record.reload.status).to eq(closed)
  end

  it "moves to the chosen milestone and remembers the previous one" do
    from = create(:milestone, project:)
    to = create(:milestone, project:)
    record = ticket(milestone: from)

    outcome = bulk_change([ record.id ], kind: "move", milestone_id: to.id).value

    expect(record.reload.milestone).to eq(to)
    expect(outcome.action.entries.sole).to include("from_milestone_id" => from.id, "to_milestone_id" => to.id)
  end

  it "leaves a history event on every changed ticket, as the single change does" do
    tickets = Array.new(2) { ticket }

    expect { bulk_change(tickets.map(&:id), kind: "close") }.to change(Ticketing::Event.where(action: "status_changed"), :count).by(2)
  end

  it "applies the same guards: a ticket whose automated run is in progress fails, the others still change" do
    held = ticket
    create(:agent_workflow, ticket: held, triage_started_at: 1.hour.ago)
    free = ticket

    outcome = bulk_change([ held.id, free.id ], kind: "close").value

    expect(free.reload.status).to eq(resolved)
    expect(held.reload.status).not_to eq(resolved)
    expect(outcome.changed).to eq(1)
    expect(outcome.failures.sole).to have_attributes(code: held.code)
    expect(outcome.action.entries.map { |entry| entry["ticket_id"] }).to eq([ free.id ])
  end

  it "fails a ticket the actor may not edit and changes nothing on it" do
    record = ticket

    outcome = bulk_change([ record.id ], kind: "close", allowed: ->(_ticket) { false }).value

    expect(record.reload.status).not_to eq(resolved)
    expect(outcome.failures.sole.message).to eq(I18n.t("member.tickets.tidy.errors.forbidden"))
    expect(outcome.action).to be_nil
  end

  it "skips a ticket outside the visible scope as if it did not exist" do
    hidden = create(:ticket, organization:, project: create(:project, organization:))

    outcome = bulk_change([ hidden.id ], kind: "close").value

    expect(hidden.reload.status).not_to eq(resolved)
    expect(outcome).to have_attributes(changed: 0, skipped: 1)
    expect(Ticketing::BulkAction.count).to eq(0)
  end

  it "counts a ticket already as asked as skipped, not as changed" do
    record = ticket(status: resolved)

    expect(bulk_change([ record.id ], kind: "close").value).to have_attributes(changed: 0, skipped: 1)
  end

  it "keeps going when a service raises on one ticket" do
    broken = ticket
    fine = ticket
    allow(Ticketing::ChangeStatus).to receive(:call).and_call_original
    allow(Ticketing::ChangeStatus).to receive(:call).with(hash_including(ticket: broken)).and_raise(ActiveRecord::Deadlocked)

    outcome = bulk_change([ broken.id, fine.id ], kind: "close").value

    expect(fine.reload.status).to eq(resolved)
    expect(outcome.failures.sole.message).to eq(I18n.t("member.tickets.tidy.errors.ticket_failed"))
  end

  it "refuses an empty selection, an unknown kind and more than the limit" do
    expect(bulk_change([], kind: "close").error.code).to eq("R422-TICKET-036")
    expect(bulk_change([ ticket.id ], kind: "delete").error.code).to eq("R422-TICKET-026")

    stub_const("Ticketing::Constants::TIDY_GROUP_LIMIT", 1)
    expect(bulk_change([ SecureRandom.uuid, SecureRandom.uuid ], kind: "close").error.code).to eq("R422-TICKET-025")
  end
end
