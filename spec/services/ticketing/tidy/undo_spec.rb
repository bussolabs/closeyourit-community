# frozen_string_literal: true

require "rails_helper"

# CYRA-1149 — a bulk change is undone only by its author, within 24 hours, once. Tickets changed by
# someone else since are left as they are and named.
RSpec.describe Ticketing::Tidy::Undo do
  let(:organization) { create(:organization) }
  let(:project) { create(:project, organization:) }
  let(:author) { create(:account).tap { |account| create(:membership, account:, organization:, role: :owner) } }
  let(:colleague) { create(:account).tap { |account| create(:membership, account:, organization:, role: :admin) } }
  let!(:resolved) { create(:ticket_status, :done, organization:, code: "resolved") }
  let(:allow_all) { ->(_ticket) { true } }
  let(:open_status) { create(:ticket_status, organization:, code: "open") }
  let(:tickets) { Array.new(5) { create(:ticket, organization:, project:, status: open_status) } }

  def visible = Ticketing::Ticket.where(project_id: project.id)

  def close_all
    Ticketing::Tidy::BulkChange.call(organization:, actor: author, tickets: visible, ticket_ids: tickets.map(&:id),
                                     kind: "close", allowed: allow_all).value.action
  end

  def undo(action, actor: author, now: Time.current)
    described_class.call(organization:, action:, actor:, tickets: visible, allowed: allow_all, now:)
  end

  it "puts the five tickets back as they were, with a history event on each" do
    action = close_all

    outcome = nil
    expect { outcome = undo(action).value }.to change(Ticketing::Event.where(action: "status_changed"), :count).by(5)

    expect(outcome.restored).to eq(5)
    expect(tickets.map { |record| record.reload.status }).to all(eq(open_status))
    expect(action.reload).to be_undone
  end

  it "works only once" do
    action = close_all
    undo(action)

    result = undo(action.reload)

    expect(result.error.code).to eq("R409-TICKET-029")
  end

  it "refuses a colleague and leaves the tickets closed" do
    action = close_all

    result = undo(action, actor: colleague)

    expect(result.error.code).to eq("R403-TICKET-028")
    expect(tickets.map { |record| record.reload.status }).to all(eq(resolved))
    expect(action.reload).not_to be_undone
  end

  it "refuses a change older than 24 hours, saying the limit" do
    action = close_all

    result = undo(action, now: 25.hours.from_now)

    expect(result.error.code).to eq("R422-TICKET-030")
    expect(result.error.message).to include("24")
    expect(tickets.map { |record| record.reload.status }).to all(eq(resolved))
  end

  it "leaves a ticket changed by someone else since, and names it" do
    action = close_all
    other = create(:ticket_status, organization:, label: "Riaperto")
    changed = tickets.first
    changed.update!(status: other)

    outcome = undo(action).value

    expect(outcome.restored).to eq(4)
    expect(outcome.changed_since).to eq([ changed.code ])
    expect(changed.reload.status).to eq(other)
  end

  it "restores the previous milestone" do
    from = create(:milestone, project:)
    to = create(:milestone, project:)
    record = create(:ticket, organization:, project:, milestone: from)
    action = Ticketing::Tidy::BulkChange.call(organization:, actor: author, tickets: visible, ticket_ids: [ record.id ],
                                              kind: "move", milestone_id: to.id, allowed: allow_all).value.action

    undo(action)

    expect(record.reload.milestone).to eq(from)
  end
end
