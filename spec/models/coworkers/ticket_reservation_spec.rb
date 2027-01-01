# frozen_string_literal: true

require "rails_helper"

RSpec.describe Coworkers::TicketReservation do
  let(:organization) { create(:organization) }
  let(:account) { create(:account).tap { |a| create(:membership, organization:, account: a, role: :owner) } }
  let(:project) { create(:project, organization:) }
  let(:ticket) { create(:ticket, organization:, project:) }

  def give_to_puckies(**claim)
    ticket.update!(execution_destination: "puckies", execution_version: 1, execution_proposal_id: SecureRandom.uuid, **claim)
  end

  def waiting_assignment
    puck = Coworkers::Puck.create!(organization:, account:, name: "Review", instructions: "Inspect")
    run = puck.runs.create!(kind: "chat", status: "completed", input: "Check", account:,
                            scope: Coworkers::Scope.capture(account:, organization:, puck:))
    Coworkers::Assignment.create!(ticket_id: ticket.id, project_id: project.id, organization_id: organization.id,
                                  account_id: account.id, puck_id: puck.id, run_id: run.id,
                                  proposal_id: ticket.execution_proposal_id, version: 1, expires_at: 1.hour.from_now,
                                  objective: ticket.title, status: "waiting", token_limit: 1, runtime_seconds: 1)
                          .tap { it.events.create!(position: 1, kind: "approved") }
  end

  it "keeps a ticket held by a Puck, even once the time of the claim is over" do
    give_to_puckies(execution_claim_id: SecureRandom.uuid, execution_claim_until: 1.minute.ago)

    expect(ticket.destroy).to be(false)
    expect(ticket.errors.full_messages).to eq([ I18n.t("member.assistant.proposals.errors.claim_unresolved") ])
    expect(Ticketing::Ticket.exists?(ticket.id)).to be(true)
  end

  it "sees a claim granted after the ticket was loaded" do
    loaded = Ticketing::Ticket.find(ticket.id)
    give_to_puckies(execution_claim_id: SecureRandom.uuid, execution_claim_until: 1.hour.from_now)

    expect(loaded.destroy).to be(false)
  end

  it "closes the waiting assignment of a ticket that goes" do
    give_to_puckies
    assignment = waiting_assignment

    expect(ticket.destroy).to be_truthy
    expect(assignment.reload.status).to eq("cancelled")
    expect(assignment.events.order(:position).pluck(:kind, :reason)).to eq([ [ "approved", nil ], [ "cancelled", "ticket_removed" ] ])
  end

  it "lets go a ticket nobody gave to the Puckies" do
    expect(ticket.destroy).to be_truthy
  end

  # The refusal must come before any other cleanup of the ticket.
  it "runs first, and does not belong to the engine" do
    first = Ticketing::Ticket._destroy_callbacks.find { it.kind == :before }

    expect(first.filter).to eq(:keep_ticket_held_by_a_puck)
    expect(Ticketing::Ticket.instance_method(first.filter).owner).to eq(described_class)
  end
end
