# frozen_string_literal: true

require "rails_helper"

RSpec.describe Home::Approvals::Queue do
  let(:organization) { create(:organization) }
  let(:account) { create(:account) }
  let!(:membership) { create(:membership, account:, organization:, role: :owner) }
  let(:project) { create(:project, organization:) }
  let(:visible_projects) { Projects::Project.where(id: project.id) }
  let(:visible_tickets) { Ticketing::Ticket.where(project_id: visible_projects.select(:id)) }
  let(:review_status) { create(:ticket_status, :in_review, organization:) }

  def batch(**filters)
    described_class.call(account:, organization:, visible_projects:, visible_tickets:, **filters)
  end

  def create_ticket(**attributes)
    create(:ticket, organization:, project:, **attributes)
  end

  def create_review(**attributes) = create_ticket(status: review_status, reviewer: account, **attributes)

  def create_secret_request(**attributes)
    create(:secret_change_request, project:, organization:, requested_by: create(:account), **attributes)
  end

  # "Ask for details" on a ticket: the comment, then the event, in the order the queue expects.
  def ask_on!(ticket)
    comment = ticket.comments.create!(body: "Which environment?", author: account)
    Ticketing::Event.create!(organization:, ticket:, actor: account, actor_name: account.name,
                             action: Home::Approvals::Decide::ASK_ACTION, data: { "comment_id" => comment.id })
  end

  it "is empty when nothing waits" do
    expect(batch).to have_attributes(total: 0, items: [])
    expect(batch.any?).to be(false)
  end

  describe "what waits" do
    it "holds the reviews and the secret changes, each with its key and its state" do
      review = create_review
      request = create_secret_request

      expect(batch.items.to_h { |item| [ item.key, item.state ] })
        .to eq("review:#{review.id}" => "review", "secret_change:#{request.id}" => "secret_change")
      expect(batch).to have_attributes(total: 2, totals: { "review" => 1, "secret_change" => 1 })
    end

    it "puts what has been still for longer on top" do
      recent = create_review(title: "Recent")
      old = create_review(title: "Old")
      old.update_column(:updated_at, 1.year.ago)
      recent.update_column(:updated_at, 1.hour.ago)

      expect(batch.items.map(&:subtitle)).to eq(%w[Old Recent])
    end

    # The limit cuts the ROWS loaded, never the numbers: the filters must say how many really wait.
    it "cuts the rows at the limit but not the counts, nor the counts by state" do
      3.times { create_review }

      expect(batch(limit: 2).items.size).to eq(2)
      expect(batch(limit: 2)).to have_attributes(total: 3, totals: { "review" => 3 })
    end

    it "holds only the reviews asked to this account" do
      colleague = create(:account)
      create(:membership, account: colleague, organization:, role: :member)
      create_ticket(status: review_status, reviewer: colleague)
      create_ticket(status: review_status, reviewer: nil)

      expect(batch.total).to eq(0)
    end

    # CYRA-316 — a decision on a ticket already closed is dead work: out of the pile and out of the counts.
    it "leaves out a review whose status is also a final one" do
      create_review(status: create(:ticket_status, :done, organization:, review_gate: true))

      expect(batch).to have_attributes(total: 0, totals: {})
    end
  end

  describe "waiting for an answer" do
    let!(:ticket) { create_review }

    it "marks the row and sends it to the bottom until somebody answers" do
      other = create_review(title: "No question asked")
      other.update_column(:updated_at, 1.hour.ago)
      ticket.update_column(:updated_at, 1.year.ago)
      ask_on!(ticket)

      items = batch.items

      expect(items.first.subtitle).to eq("No question asked")
      expect(items.last).to have_attributes(key: "review:#{ticket.id}", state: "waiting", waiting_since: be_present)
    end

    it "gives the row back to its state when somebody else answers" do
      colleague = create(:account)
      create(:membership, account: colleague, organization:, role: :member)
      ask_on!(ticket)
      travel_to(1.minute.from_now) { ticket.comments.create!(body: "Here is the answer", author: colleague) }

      expect(batch.items.first).to have_attributes(state: "review", waiting_since: nil)
    end

    # Marking a row moves its count from one state to another: it makes none up and loses none.
    it "moves the count without changing the total, and does not wait for the viewer" do
      2.times { create_review }
      ask_on!(ticket)

      expect(batch).to have_attributes(total: 3, totals: { "review" => 2, "waiting" => 1 }, awaiting_viewer: 2)
    end
  end

  # The filter is there to work through one kind of decision from start to end: it cuts the rows WITHOUT touching
  # the counts, or the other states would vanish from the menu as soon as one is on. CYRA-290
  describe "filter by state" do
    let!(:review) { create_review }

    before { create_secret_request }

    it "keeps only the rows of the chosen state, and all the counts" do
      filtered = batch(state: "review")

      expect(filtered.items.map(&:key)).to eq([ "review:#{review.id}" ])
      expect(filtered).to have_attributes(filter: "review", total: 2, totals: { "review" => 1, "secret_change" => 1 })
    end

    it "shows an empty pile on a state without rows, not the whole queue" do
      expect(batch(state: "waiting")).to have_attributes(filter: "waiting", items: [], total: 2)
    end

    # A made-up address must neither break a page that is only read nor show it empty. The states that left with
    # the machines count as made up. CYRA-1512
    it "takes a state that does not exist, or no longer does, as no filter" do
      %w[made-up awaiting_approval awaiting_autopilot_approval review_blocked clarification retrying].each do |state|
        expect(batch(state:)).to have_attributes(filter: nil, items: have_attributes(size: 2)), state
      end
    end
  end

  # CYRA-790 — the cut of the rows does NOT decide which filters are valid: a project whose rows fall past it is
  # still a choice of the menu, and its filter still shows its work.
  describe "filter by project" do
    let(:other_project) { create(:project, organization:) }
    let(:visible_projects) { Projects::Project.where(id: [ project.id, other_project.id ]) }

    def create_review_elsewhere(**attributes) = create_review(project: other_project, **attributes)

    it "shows and counts the decisions of the second project when the first one fills the cut" do
      3.times { create_review }
      expected = create_review_elsewhere
      expected_too = create_review_elsewhere

      filtered = batch(project: other_project.key, limit: 2)

      expect(filtered.items.map(&:key)).to contain_exactly("review:#{expected.id}", "review:#{expected_too.id}")
      expect(filtered).to have_attributes(project: other_project.key, total: 2, totals: { "review" => 2 })
    end

    it "offers also the projects whose rows fall past the cut" do
      3.times { create_review }
      create_review_elsewhere

      expect(batch(limit: 2).projects.map(&:key)).to contain_exactly(project.key, other_project.key)
    end

    it "offers the projects of every kind of decision, and filters them all" do
      create_review_elsewhere
      request = create_secret_request

      expect(batch.projects.map(&:key)).to contain_exactly(project.key, other_project.key)
      expect(batch(project: project.key).items.map(&:key)).to eq([ "secret_change:#{request.id}" ])
    end

    # A project I see is a valid filter: without decisions the answer is "none", and the menu keeps it, or it
    # could not be switched off.
    it "shows an empty queue on a project without decisions, and keeps it in the menu" do
      create_review

      filtered = batch(project: other_project.key)

      expect(filtered).to have_attributes(items: [], project: other_project.key)
      expect(filtered.projects.map(&:key)).to include(other_project.key)
    end

    it "takes a key I do not see as no filter, not as an empty queue" do
      create_review

      expect(batch(project: "ZZZZ")).to have_attributes(project: nil, items: have_attributes(size: 1))
    end
  end

  # CYRA-316 — label and color ready for the badge, so the step of the ticket is read without opening it.
  describe "the status of the ticket on the row" do
    it "is the status of the ticket under review" do
      create_review(status: create(:ticket_status, :in_review, organization:, color: "violet"))

      expect(batch.items.first.ticket_status).to have_attributes(label: "In Review", color: "violet")
    end

    it "is missing on a secret change, which has no ticket" do
      create_secret_request

      expect(batch.items.first.ticket_status).to be_nil
    end
  end

  # CYRA-284 — the checkbox is shown by the queue and honoured by the card: if the two drifted apart, a selection
  # would offer rows it then skips in silence.
  describe "#bulk_approvable, the same as Detail::Card#bulk_approvable?" do
    def selectable(as: account)
      items = described_class.call(account: as, organization:, visible_projects:, visible_tickets:).items
      items.each do |item|
        card = Home::Approvals::Detail.call(account: as, organization:, visible_projects:, visible_tickets:,
                                            key: item.key)
        expect(item.bulk_approvable).to eq(card.bulk_approvable?), "they differ on #{item.key}"
      end
      items.to_h { |item| [ item.key, item.bulk_approvable ] }
    end

    it "is true on what this account may approve" do
      review = create_review
      request = create_secret_request

      expect(selectable).to eq("review:#{review.id}" => true, "secret_change:#{request.id}" => true)
    end

    # The reviewer without tickets.edit sees the row but cannot decide: no checkbox.
    it "is false for a reviewer who cannot edit the ticket" do
      reviewer = create(:account)
      create(:membership, account: reviewer, organization:, role: :member)
      create(:project_membership, account: reviewer, project:)
      ticket = create_ticket(status: review_status, reviewer:)

      expect(selectable(as: reviewer)).to eq("review:#{ticket.id}" => false)
    end
  end
end
