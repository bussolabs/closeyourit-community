# frozen_string_literal: true

require "rails_helper"

# CYRA-184, CYRA-1512 — a person's mark on a ticket: "blocked" keeps it for people, "allowed" opens it to the
# agents, the reset takes the mark away.
RSpec.describe Ticketing::SetAgentEligibility do
  let(:ticket) { create(:ticket, description: "Body") }
  let(:actor) { ticket.reporter }

  def mark(eligibility, reason: nil, by: actor)
    described_class.call(ticket:, source: :human, eligibility:, reason:, actor: by)
  end

  def reset(by: actor) = described_class.call(ticket:, source: :reset, actor: by)

  def choices = ticket.events.where(action: "agent_eligibility_overridden").order(:created_at, :id)

  it "keeps a ticket for people, with who said it, when and why" do
    expect(mark("blocked", reason: "I am doing it by hand.")).to be_ok

    expect(ticket.reload).to be_people_only
    expect(ticket).to have_attributes(
      agent_eligibility: "blocked", agent_eligibility_source: "human", agent_eligibility_reason: "I am doing it by hand.",
      agent_eligibility_decided_by: actor, agent_eligibility_decided_at: be_present
    )
  end

  it "opens it again, and another person may do it" do
    other = create(:account).tap { |account| create(:membership, account:, organization: ticket.project.organization) }
    mark("blocked", reason: "I am doing it by hand.")

    expect(mark("allowed", by: other)).to be_ok

    expect(ticket.reload).not_to be_people_only
    expect(ticket).to have_attributes(agent_eligibility: "allowed", agent_eligibility_source: "human",
                                      agent_eligibility_reason: nil, agent_eligibility_decided_by: other)
  end

  it "writes the choice in the history, signed by the person" do
    god = create(:account)

    described_class.call(ticket:, source: :human, eligibility: "blocked", reason: "By hand.", actor:, true_actor: god)

    event = choices.sole
    expect(event).to have_attributes(actor:, true_actor: god)
    expect(event.data).to eq("agent_eligibility" => { "from" => "pending", "to" => "blocked" }, "reason" => "By hand.")
  end

  it "writes nothing when the same person says the same thing again" do
    mark("blocked", reason: "By hand.")

    expect { mark("blocked", reason: "By hand.") }.not_to change(Ticketing::Event, :count)
    expect { mark("blocked", reason: "It touches the contract.") }.to change(Ticketing::Event, :count).by(1)
  end

  it "updates the open page once the change is saved" do
    allow(Turbo::StreamsChannel).to receive(:broadcast_replace_to)

    mark("blocked", reason: "By hand.")

    expect(Turbo::StreamsChannel).to have_received(:broadcast_replace_to).once.with(
      Realtime::Streams.ticket(ticket), target: "#{ActionView::RecordIdentifier.dom_id(ticket)}_agent_eligibility",
                                        partial: "member/tickets/agent_eligibility", locals: { ticket: }
    )
  end

  describe "the reset" do
    it "takes the mark away: the ticket is allowed again, with no reason and no author" do
      mark("blocked", reason: "By hand.")

      expect(reset).to be_ok

      expect(ticket.reload).not_to be_people_only
      expect(ticket).to have_attributes(
        agent_eligibility: "allowed", agent_eligibility_source: "automatic", agent_eligibility_reason: nil,
        agent_eligibility_decided_by: nil, agent_eligibility_decided_at: nil
      )
    end

    it "is signed by the person who asks for it" do
      mark("blocked", reason: "By hand.")

      reset

      expect(choices.last).to have_attributes(actor:)
      expect(choices.last.data).to eq("agent_eligibility" => { "from" => "blocked", "to" => "allowed" })
    end

    # Nothing to take away: an old opinion of the machines is no mark.
    it "leaves alone a ticket no person marked" do
      %i[pending allowed blocked].each do |old|
        ticket.update_columns(agent_eligibility: Ticketing::Ticket.agent_eligibilities[old])

        expect { expect(reset).to be_ok }.not_to change(Ticketing::Event, :count)
        expect(ticket.reload.agent_eligibility).to eq(old.to_s)
      end
    end
  end

  describe "what it refuses" do
    it "refuses anything that is not a yes or a no" do
      [ "pending", "", nil ].each do |value|
        expect(mark(value).error.code).to eq("R422-TICKET-013")
      end
      expect(ticket.reload.agent_eligibility_source).to eq("automatic")
    end

    it "refuses an unknown source, the old automatic check included" do
      %i[automatic go_ahead invalidate magic].each do |source|
        expect(described_class.call(ticket:, source:, eligibility: "allowed").error.code).to eq("R422-TICKET-012")
      end
    end
  end
end
