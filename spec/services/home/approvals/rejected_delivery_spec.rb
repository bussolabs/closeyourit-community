# frozen_string_literal: true

require "rails_helper"

# CYRA-1422 — Approvals no longer offers a delivery a person already rejected: neither the queue nor the
# card under either key, and a saved link cannot decide it again. A newer delivery comes back once, and a
# reviewer who also decides the automated work meets it in one row. Nothing changes the work's state.
RSpec.describe "Approvals and a rejected delivery" do
  let(:organization) { create(:organization) }
  let(:account) { create(:account) }
  let!(:membership) { create(:membership, account:, organization:, role: :owner) }
  let(:project) { create(:project, organization:) }
  let(:visible_projects) { Projects::Project.where(id: project.id) }
  let(:visible_tickets) { Ticketing::Ticket.where(project_id: visible_projects.select(:id)) }
  let(:review_status) { create(:ticket_status, :in_review, organization:, position: 2) }
  let!(:in_progress) { create(:ticket_status, :in_progress, organization:, position: 1) }

  before { organization.update_column(:cto_id, account.id) }

  # A delivery the system checked, waiting for a person, on a ticket in review whose reviewer is `reviewer`.
  def delivery(reviewer: account, verified_at: 10.minutes.ago)
    ticket = create(:ticket, organization:, project:, status: review_status, reviewer:)
    create(:agent_workflow, ticket:, planned_at: verified_at - 3.minutes, approved_at: verified_at - 2.minutes,
                            autopilot_completed_at: verified_at - 1.minute, candidate_verified_at: verified_at)
  end

  def queue(as: account, **filters)
    Home::Approvals::Queue.call(account: as, organization:, visible_projects:, visible_tickets:, **filters)
  end

  def card(key, as: account)
    Home::Approvals::Detail.call(account: as, organization:, visible_projects:, visible_tickets:, key:)
  end

  def decide(key, decision, as: account, text: "Not this way")
    Home::Approvals::Decide.call(account: as, organization:, visible_projects:, visible_tickets:,
                                 key:, decision:, text:)
  end

  def keys_of(workflow) = [ "agent_plan:#{workflow.id}", "review:#{workflow.ticket_id}" ]

  def rows_for(batch, workflow) = batch.items.count { |item| keys_of(workflow).include?(item.key) }

  describe "AC-1: a rejected delivery does not ask for a second decision" do
    let(:workflow) { delivery }

    before { expect(decide("agent_plan:#{workflow.id}", :reject)).to be_ok }

    it "leaves the queue, its counts and its board rows" do
      batch = queue

      expect(rows_for(batch, workflow)).to eq(0)
      expect(batch.total).to eq(0)
      expect(batch.scope_items).to be_empty
    end

    it "is not found under either key, one at a time or in a selection" do
      keys_of(workflow).each { |key| expect(card(key)).to be_nil, key }

      cards = Home::Approvals::Detail.call_many(account:, organization:, visible_projects:, visible_tickets:,
                                                keys: keys_of(workflow))
      expect(cards.values).to all(be_nil)
    end

    it "skips both keys in a bulk approval" do
      result = Home::Approvals::BulkApprove.call(account:, organization:, visible_projects:, visible_tickets:,
                                                 keys: keys_of(workflow))
      expect(result.value).to have_attributes(approved: 0, skipped: 2)
    end

    it "refuses a second decision from a saved link" do
      keys_of(workflow).each do |key|
        %i[approve reject].each do |decision|
          expect(decide(key, decision).error.code).to eq("R404-APPROVAL-001"), "#{decision} on #{key}"
        end
      end
    end

    it "stays out when the ticket is moved back to review without a new delivery" do
      # Decide moved the ticket it loaded itself: the association still holds the factory's status, and
      # an update from there would save nothing. Read it again, so the move back to review is real.
      ticket = workflow.ticket.reload
      expect(ticket.status).to eq(in_progress)
      ticket.update!(status: review_status)
      expect(Ticketing::Ticket.find(ticket.id).status).to eq(review_status)
      expect(Ticketing::Ticket.awaiting_review_by(account).where(id: ticket.id)).to exist

      expect(rows_for(queue, workflow)).to eq(0)
      expect(card("review:#{workflow.ticket_id}")).to be_nil
      expect(card("agent_plan:#{workflow.id}")).to be_nil

      # Control: the ticket is in review and the delivery is waiting, so only the rejection keeps it out.
      # Without it the same delivery is offered again — the status gate is not what hid it.
      Ticketing::Event.where(ticket_id: ticket.id, action: "review_rejected").delete_all
      expect(rows_for(queue, workflow)).to eq(1)
      expect(card("agent_plan:#{workflow.id}")).to be_present
    end

    it "keeps the review row out for a reviewer who does not decide, back in review, until the rejection goes" do
      reviewer = create(:account)
      create(:membership, account: reviewer, organization:, role: :member)
      create(:project_membership, account: reviewer, project:)
      rejected = delivery(reviewer:)
      expect(decide("agent_plan:#{rejected.id}", :reject)).to be_ok

      ticket = Ticketing::Ticket.find(rejected.ticket_id)
      expect(ticket.status).to eq(in_progress)
      ticket.update!(status: review_status)
      expect(Ticketing::Ticket.find(ticket.id).status).to eq(review_status)
      expect(Ticketing::Ticket.awaiting_review_by(reviewer).where(id: ticket.id)).to exist

      expect(queue(as: reviewer).items.map(&:key)).to be_empty
      expect(queue(as: reviewer).total).to eq(0)
      expect(card("review:#{ticket.id}", as: reviewer)).to be_nil
      expect(decide("review:#{ticket.id}", :reject, as: reviewer).error.code).to eq("R404-APPROVAL-001")

      Ticketing::Event.where(ticket_id: ticket.id, action: "review_rejected").delete_all
      expect(queue(as: reviewer).items.map(&:key)).to eq([ "review:#{ticket.id}" ])
      expect(card("review:#{ticket.id}", as: reviewer)).to be_present
    end

    it "changes nothing on the work: the delivery stays where the hold left it" do
      snapshot = workflow.reload.attributes

      queue
      keys_of(workflow).each { |key| card(key) }

      expect(workflow.reload.attributes).to eq(snapshot)
      expect(Agents::Workflows::PhaseResolver.phase(workflow, Set.new)).to eq("awaiting_autopilot_approval")
      expect(workflow.ticket.reload.status).to eq(in_progress)
    end
  end

  describe "AC-2: a newer delivery appears once, holds stay put" do
    it "shows one row for a different attempt even when the clock did not advance" do
      workflow = delivery
      candidate = create(:agent_delivery_candidate, :verified_passing, workflow:, organization:)
      workflow.update!(review_candidate: candidate, candidate_verified_at: candidate.verified_at)
      Ticketing::Event.create!(organization:, ticket: workflow.ticket, action: "review_rejected",
                               created_at: candidate.verified_at, data: { mode: "hold", delivery: {
                                 candidate_id: candidate.id, head_sha: candidate.head_sha, attempt_id: "previous"
                               } })
      expect(queue.items.map(&:key)).to eq([ "agent_plan:#{workflow.id}" ])
      expect(queue.total).to eq(1)
      expect(card("agent_plan:#{workflow.id}")).to be_present
    end

    it "brings back, in one row, a delivery checked after the rejection" do
      workflow = delivery(verified_at: 2.hours.ago)
      expect(decide("agent_plan:#{workflow.id}", :reject)).to be_ok
      workflow.update!(candidate_verified_at: Time.current)
      workflow.ticket.reload.update!(status: review_status)
      expect(Ticketing::Ticket.find(workflow.ticket_id).status).to eq(review_status)

      batch = queue
      expect(rows_for(batch, workflow)).to eq(1)
      expect(batch.totals).to eq("awaiting_autopilot_approval" => 1)
      expect(card("agent_plan:#{workflow.id}")).to be_present
    end

    it "keeps an explicit hold stopped and in its own row" do
      held = delivery
      held.update!(blocked_at: Time.current, blocked_phase: "autopilot", blocked_kind: "held_by_person",
                   blocked_reason: "held_by_person: CTO")
      held.ticket.update!(status: in_progress)
      Ticketing::Event.create!(organization:, ticket: held.ticket, actor: account, action: "review_rejected",
                               data: { "reason" => "No" })

      batch = queue

      expect(batch.items.map(&:key)).to eq([ "agent_plan:#{held.id}" ])
      expect(batch.items.first.state).to eq("review_blocked")
      expect(held.reload).to have_attributes(blocked_kind: "held_by_person", candidate_verified_at: be_present)
    end

    it "keeps the other deliveries and the plain reviews when the filters are on" do
      rejected = delivery
      expect(decide("agent_plan:#{rejected.id}", :reject)).to be_ok
      waiting = delivery
      plain_review = create(:ticket, organization:, project:, status: review_status, reviewer: account)

      %i[awaiting_autopilot_approval review].each do |state|
        batch = queue(state: state.to_s, project: project.key)
        expect(batch.items.map(&:key)).to eq(state == :review ? [ "review:#{plain_review.id}" ] : [ "agent_plan:#{waiting.id}" ])
        expect(batch.totals).to eq("awaiting_autopilot_approval" => 1, "review" => 1)
      end
    end
  end

  describe "R-2: the Approvals page reads the rejections once, whatever its length" do
    let(:reviewer) do
      create(:account).tap do |reviewer|
        create(:membership, account: reviewer, organization:, role: :member)
        create(:project_membership, account: reviewer, project:)
      end
    end

    # `count` rejected deliveries and `count` waiting ones, reviewed by `reviewer` (who meets them as review
    # rows) and decided by the CTO (who meets them as workflow rows), plus `count` plain reviews for each.
    def grow(count)
      count.times do
        rejected = delivery(reviewer:)
        Ticketing::Event.create!(organization:, ticket: rejected.ticket, actor: account, action: "review_rejected",
                                 data: { "reason" => "No" })
        delivery(reviewer:)
        create(:ticket, organization:, project:, status: review_status, reviewer:)
        create(:ticket, organization:, project:, status: review_status, reviewer: account)
      end
    end

    # The comparison the subquery always writes out, whatever form the action value takes in the SQL text
    # (a quoted literal or a bind): matching on the value found no query at all, so the guard measured nothing.
    def subquery_mark = 'SELECT "agents_workflows"."ticket_id" FROM "agents_workflows" WHERE (EXISTS (SELECT 1 FROM ticketing_events'

    # The three queries of the review rows, each with the subquery inside: the project menu, the rows and their
    # count. Never one per row, and the same with a filter on.
    def review_row_queries = 3

    # The reads of the rejections a page makes, kept apart: the aggregate over the workflows it resolved
    # (RejectedDelivery.rejected_ids, one query each — see its own spec — and one call per perimeter), the
    # subquery that keeps rejected deliveries out of the review rows (inside the project menu, the count and
    # the rows, never one per row), and every query of the page that touches the events at all.
    def rejection_reads
      aggregates = 0
      allow(Agents::Workflows::RejectedDelivery).to receive(:rejected_ids).and_wrap_original do |original, *args|
        aggregates += 1
        original.call(*args)
      end
      sql = captured_sql { yield }
      { aggregate: aggregates,
        subquery: sql.count { |query| query.include?(subquery_mark) },
        events: sql.count { |query| query.include?("ticketing_events") } }
    end

    let(:pages) do
      { cto: -> { queue },
        cto_by_project: -> { queue(project: project.key) },
        cto_by_state: -> { queue(state: "awaiting_autopilot_approval") },
        reviewer: -> { queue(as: reviewer) },
        reviewer_by_project_and_state: -> { queue(as: reviewer, project: project.key, state: "review") } }
    end

    it "does not grow with the deliveries and the reviews on the page, with or without filters" do
      grow(1)
      small = pages.transform_values { |page| rejection_reads { page.call } }
      small_totals = pages.transform_values { |page| page.call.total }
      grow(4)
      large = pages.transform_values { |page| rejection_reads { page.call } }

      # Not an empty equality: every page does read the rejections, by subquery in its review rows.
      expect(small.transform_values { |reads| reads[:subquery] }).to eq(pages.keys.index_with { review_row_queries })
      expect(large).to eq(small)
      expect(pages.transform_values { |page| page.call.total }).to eq(small_totals.transform_values { |total| total * 5 })
    end

    it "reads the workflows in one aggregate per perimeter and the review rows by subquery" do
      grow(3)
      expect(queue.total).to eq(6)
      expect(queue(as: reviewer).total).to eq(6)

      expect(rejection_reads { queue }).to include(aggregate: 1)
      expect(rejection_reads { queue(project: project.key) }).to include(aggregate: 2)
      expect(rejection_reads { queue(as: reviewer) }[:subquery]).to eq(review_row_queries)
      expect(rejection_reads { queue(as: reviewer, project: project.key) }[:subquery]).to eq(review_row_queries)
    end
  end

  describe "AC-3: a reviewer who also decides" do
    it "processes both saved keys as a single bulk decision" do
      create(:ticket_status, :done, organization:, position: 3)
      workflow = delivery
      result = Home::Approvals::BulkApprove.call(account:, organization:, visible_projects:, visible_tickets:,
                                                 keys: keys_of(workflow).reverse)
      expect(result.value).to have_attributes(approved: 1, skipped: 1, failed: 0)
      expect(Ticketing::Event.where(ticket: workflow.ticket, action: "review_approved").count).to eq(1)
    end

    it "meets a delivery in one row when they are the effective CTO" do
      workflow = delivery

      batch = queue
      expect(batch.items.map(&:key)).to eq([ "agent_plan:#{workflow.id}" ])
      expect(batch.total).to eq(1)
    end

    it "meets a newer delivery after a rejection in one row when the project lets the reviewer decide" do
      reviewer = create(:account)
      create(:membership, account: reviewer, organization:, role: :member)
      create(:project_membership, account: reviewer, project:)
      project.update!(reviewer_can_decide: true)
      workflow = delivery(reviewer:, verified_at: 2.hours.ago)
      Ticketing::Event.create!(organization:, ticket: workflow.ticket, actor: account, action: "review_rejected",
                               created_at: 90.minutes.ago, data: { "reason" => "No" })
      workflow.update!(candidate_verified_at: Time.current)

      batch = queue(as: reviewer)
      expect(rows_for(batch, workflow)).to eq(1)
      expect(batch.total).to eq(1)
      expect(queue(as: reviewer, project: project.key).total).to eq(1)
    end

    it "keeps the review row for a reviewer who does not decide the automated work" do
      reviewer = create(:account)
      create(:membership, account: reviewer, organization:, role: :member)
      create(:project_membership, account: reviewer, project:)
      workflow = delivery(reviewer:)

      expect(queue(as: reviewer).items.map(&:key)).to eq([ "review:#{workflow.ticket_id}" ])
    end
  end
end
