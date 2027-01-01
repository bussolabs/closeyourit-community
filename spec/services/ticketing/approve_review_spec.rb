# frozen_string_literal: true

require "rails_helper"

RSpec.describe Ticketing::ApproveReview do
  let(:org) { create(:organization) }
  let(:project) { create(:project, organization: org) }
  let(:in_review) { create(:ticket_status, :in_review, organization: org, position: 2) }
  let!(:resolved) { create(:ticket_status, :done, organization: org, position: 3) }
  let(:ticket) { create(:ticket, organization: org, project: project, status: in_review) }
  let(:actor) { ticket.reporter }

  def approve(**overrides)
    described_class.call(**{ organization: org, ticket: ticket, actor: actor }.merge(overrides))
  end

  it "moves the ticket to the first done status" do
    expect(approve).to be_ok
    expect(ticket.reload.status).to eq(resolved)
  end

  it "picks the done status by position and ignores the inactive ones" do
    create(:ticket_status, :done, organization: org, position: 1, active: false, label: "Archived")
    closed = create(:ticket_status, :done, organization: org, position: 2, label: "Closed")

    approve

    expect(ticket.reload.status).to eq(closed)
  end

  it "records a review_approved event with the labels before and after, without a reason" do
    expect { approve }.to change(Ticketing::Event, :count).by(1)

    event = Ticketing::Event.last
    expect(event.action).to eq("review_approved")
    expect(event.actor).to eq(actor)
    expect(event.data).to eq("status" => { "from" => in_review.label, "to" => resolved.label })
  end

  it "records who was really there during an impersonation" do
    god = create(:account)

    approve(true_actor: god)

    expect(Ticketing::Event.last.true_actor).to eq(god)
  end

  it "notifies and leaves no comment" do
    expect { approve }.to not_change(Ticketing::Comment, :count)
      .and have_enqueued_job(Ticketing::NotifyJob)
  end

  it "lets a customer approve (CYRA-1310)" do
    customer = create(:account).tap { |account| create(:membership, account:, organization: org, role: :customer) }

    expect(approve(actor: customer)).to be_ok
    expect(ticket.reload.status).to eq(resolved)
  end

  describe "refusals" do
    it "refuses a ticket that is not in review and changes nothing" do
      working = create(:ticket_status, :in_progress, organization: org)
      ticket.update!(status: working)

      expect { @result = approve }.not_to change(Ticketing::Event, :count)

      expect(@result.error.code).to eq("R422-TICKET-006")
      expect(ticket.reload.status).to eq(working)
    end

    # A status can be closed and ask for a review at once: the ticket is over (CYRA-630).
    it "refuses a concluded ticket, even when its status asks for a review" do
      closed_in_review = create(:ticket_status, :done, organization: org, review_gate: true)
      ticket.update!(status: closed_in_review)

      expect { @result = approve }.not_to change(Ticketing::Event, :count)

      expect(@result.error.code).to eq("R409-WORKFLOW-013")
      expect(ticket.reload.status).to eq(closed_in_review)
    end

    it "refuses when the organization has no active done status" do
      resolved.update!(active: false)

      expect(approve.error.code).to eq("R422-TICKET-008")
      expect(ticket.reload.status).to eq(in_review)
    end
  end

  # Two people open the same review: the second one decides on a page that is already old.
  describe "a decision taken meanwhile" do
    let!(:stale) { Ticketing::Ticket.find(ticket.id).tap(&:status) }

    it "is not approved a second time" do
      expect(approve).to be_ok

      expect { @result = approve(ticket: stale) }.not_to change(Ticketing::Event, :count)

      expect(@result.error.code).to eq("R409-WORKFLOW-013")
    end

    it "is not approved once somebody else rejected it" do
      working = create(:ticket_status, :in_progress, organization: org, position: 1)
      expect(Ticketing::RejectReview.call(organization: org, ticket:, actor:, reason: "Missing test")).to be_ok

      expect { @result = approve(ticket: stale) }.not_to change(Ticketing::Event, :count)

      expect(@result.error.code).to eq("R422-TICKET-006")
      expect(ticket.reload.status).to eq(working)
    end
  end

  it "keeps the status when the event cannot be written" do
    allow(Ticketing::RecordActivity).to receive(:call).and_raise(ActiveRecord::RecordInvalid)

    expect { approve }.to raise_error(ActiveRecord::RecordInvalid)

    expect(ticket.reload.status).to eq(in_review)
  end

  # CYRA-1512 — the machines are off for good: what an old run left behind decides nothing any more.
  describe "with an old run left on the ticket" do
    before do
      create(:ticket_status, :in_progress, organization: org, position: 1)
      create(:github_repository, project:)
      create(:github_pull_request, ticket:, state: :open)
    end

    {
      "working on it" => { triage_started_at: 1.day.ago },
      "waiting for the approval" => { autopilot_completed_at: 1.hour.ago, candidate_verified_at: 1.hour.ago },
      "closing" => { autopilot_completed_at: 2.hours.ago, candidate_verified_at: 2.hours.ago,
                     autopilot_approved_at: 1.hour.ago, closer_staging_started_at: 30.minutes.ago },
      "blocked before production" => { autopilot_completed_at: 3.hours.ago, candidate_verified_at: 3.hours.ago,
                                       autopilot_approved_at: 2.hours.ago, closer_staging_started_at: 2.hours.ago,
                                       closer_staging_completed_at: 1.hour.ago, closer_staging_verified_at: 1.hour.ago,
                                       blocked_at: 1.hour.ago, blocked_phase: "closer_production",
                                       blocked_kind: "production_approval", blocked_reason: "production_approval" },
      "cancelled half way through its release" => { autopilot_completed_at: 3.hours.ago, candidate_verified_at: 3.hours.ago,
                                                    autopilot_approved_at: 2.hours.ago,
                                                    closer_staging_started_at: 2.hours.ago,
                                                    closer_staging_completed_at: 1.hour.ago,
                                                    closer_staging_verified_at: 1.hour.ago,
                                                    cancelled_at: 30.minutes.ago, cancellation_reason: "Stopped by hand" }
    }.each do |state, columns|
      it "resolves the ticket at once when the run was #{state}" do
        run = leave_old_run(ticket, **columns)

        expect { expect(approve(ticket: Ticketing::Ticket.find(ticket.id))).to be_ok }.not_to change { old_run(run) }

        expect(ticket.reload.status).to eq(resolved)
        expect(ticket.events.pluck(:action)).to eq([ "review_approved" ])
      end
    end
  end

  describe "prerequisites (CYRA-81)" do
    let(:open_status) { create(:ticket_status, organization: org) }
    let(:blocker) { create(:ticket, organization: org, project: project, status: open_status) }

    before { create(:ticket_dependency, ticket: ticket, blocker: blocker) }

    it "keeps the ticket in review while one is open" do
      result = nil
      expect { result = approve }
        .to not_change { ticket.reload.status_id }.and not_change(Ticketing::Event, :count)

      expect(result.error.code).to eq("R422-TICKET-014")
      expect(ticket.reload.status).to eq(in_review)
    end

    it "broadcasts nothing while one is open" do
      expect { approve }.not_to have_broadcasted_to(Realtime::Streams.project_board(ticket.project))
    end

    it "approves once they are closed" do
      blocker.update!(status: resolved)

      expect(approve).to be_ok
      expect(ticket.reload.status).to eq(resolved)
    end
  end

  describe "live update, after the commit" do
    let(:board_stream) { Realtime::Streams.project_board(ticket.project) }
    let(:card_id) { "ticketing_ticket_#{ticket.id}" }

    it "refreshes the project board without the card's HTML (CYRA-257)" do
      seen = []
      expect { approve }.to have_broadcasted_to(board_stream).exactly(:once).with { |html| seen << html }

      expect(seen.first).to include(%(action="refresh"))
      expect(seen.first).not_to include(card_id, ticket.title)
    end

    it "sends nothing when the approval is refused" do
      resolved.update!(active: false)

      expect { approve }.not_to have_broadcasted_to(board_stream)
    end
  end

  # CYRA-611 — the permission to edit tickets is not enough: machines have it too, and a machine must never
  # sign off its own work.
  describe "a person signs" do
    let(:person) { create(:account).tap { |account| create(:membership, account:, organization: org) } }
    let(:machine) { create(:account, :service).tap { |account| create(:membership, account:, organization: org) } }

    it "accepts a person" do
      expect(approve(actor: person)).to be_ok
      expect(ticket.reload.status).to eq(resolved)
    end

    it "refuses the identity of a machine and leaves the ticket where it is" do
      result = approve(actor: machine)

      expect(result.error.code).to eq("R403-TICKET-021")
      expect(result.error.status).to eq(:forbidden)
      expect(ticket.reload.status).to eq(in_review)
    end

    # Whoever is using the machine's identity by mistake has to understand which account to change.
    it "names the identity that tried to sign" do
      expect(approve(actor: machine).error.message).to include(machine.handle)
    end

    it "refuses when nobody is named" do
      expect(approve(actor: nil).error.code).to eq("R403-TICKET-021")
      expect(ticket.reload.status).to eq(in_review)
    end
  end
end
