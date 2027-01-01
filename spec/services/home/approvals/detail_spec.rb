# frozen_string_literal: true

require "rails_helper"

RSpec.describe Home::Approvals::Detail do
  let(:organization) { create(:organization) }
  let(:account) { create(:account) }
  let!(:membership) { create(:membership, account:, organization:, role: :owner) }
  let(:project) { create(:project, organization:) }
  let(:visible_projects) { Projects::Project.where(id: project.id) }
  let(:visible_tickets) { Ticketing::Ticket.where(project_id: visible_projects.select(:id)) }
  let(:review_status) { create(:ticket_status, :in_review, organization:) }

  def detail(key, as: account)
    described_class.call(account: as, organization:, visible_projects:, visible_tickets:, key:)
  end

  def create_review(**attributes)
    create(:ticket, organization:, project:, status: review_status, reviewer: account, **attributes)
  end

  describe "a key that is no card" do
    # The kinds that left with the machines are no card either: their links are answered by the page. CYRA-1512
    it "is nil on an unknown or retired kind and on an id that does not exist" do
      %w[made-up agent_plan clarification review secret_change].each do |kind|
        expect(detail("#{kind}:#{SecureRandom.uuid}")).to be_nil, kind
      end
      expect(detail("review:not-an-id")).to be_nil
      expect(detail("review")).to be_nil
    end

    it "is nil on a ticket outside the visible scopes" do
      elsewhere = create(:project, organization: create(:organization))
      ticket = create(:ticket, organization: elsewhere.organization, project: elsewhere,
                               status: create(:ticket_status, :in_review, organization: elsewhere.organization))

      expect(detail("review:#{ticket.id}")).to be_nil
    end
  end

  describe "a ticket in review" do
    it "gives the three decisions to a reviewer who may edit the ticket" do
      card = detail("review:#{create_review.id}")

      expect(card.decisions).to eq(%i[approve reject ask])
      expect(card.bulk_approvable?).to be(true)
    end

    # The reviewer without tickets.edit has the row in the queue: opening it must show the text, not a 404. What
    # is left is reading and asking, not deciding.
    it "leaves only the question to a reviewer without tickets.edit, and still opens" do
      member = create(:account)
      create(:membership, account: member, organization:, role: :member)
      create(:project_membership, account: member, project:)

      card = detail("review:#{create_review(reviewer: member).id}", as: member)

      expect(card.decisions).to eq(%i[ask])
      expect(card.bulk_approvable?).to be(false)
    end

    it "is nil when somebody else is the reviewer" do
      colleague = create(:account)
      create(:membership, account: colleague, organization:, role: :member)

      expect(detail("review:#{create_review(reviewer: colleague).id}")).to be_nil
    end

    # CYRA-316 — the queue leaves out what is already closed: a direct link must not be a way to decide dead work.
    it "is nil when its status is also a final one" do
      final_gate = create(:ticket_status, :done, organization:, review_gate: true)

      expect(detail("review:#{create_review(status: final_gate).id}")).to be_nil
    end
  end

  # CYRA-557 — the card had the description, the analysis and the acceptance criteria, all written BEFORE the work:
  # what was delivered was nowhere, and people approved on trust. The report is the story of the work.
  describe "the report of the delivered work" do
    let(:ticket) { create_review }

    it "is the current one" do
      create(:ticket_report, ticket:, organization:, body: "First draft")
      current = create(:ticket_report, ticket:, organization:, body: "What was really done")

      expect(detail("review:#{ticket.id}").report).to eq(current)
    end

    it "may be missing, and the card opens all the same" do
      expect(detail("review:#{ticket.id}")).to have_attributes(report: nil, ticket:)
    end

    # CYRA-389 — the long reason of a rejection is stored as a report: who decides again would read their own
    # words of last time in place of the work of now.
    it "skips the ones written while rejecting the work" do
      work = create(:ticket_report, ticket:, organization:, body: "What was really done")
      create(:ticket_report, ticket:, organization:, body: "An edge case is missing", source: :review_rejection)

      expect(detail("review:#{ticket.id}").report).to eq(work)
    end
  end

  it "gives approve and reject on somebody else's secret change, and no card on one's own" do
    request = create(:secret_change_request, project:, organization:, requested_by: create(:account))
    own = create(:secret_change_request, project:, organization:, requested_by: account)

    expect(detail("secret_change:#{request.id}")).to have_attributes(decisions: %i[approve reject], ticket: nil, project:)
    expect(detail("secret_change:#{own.id}")).to be_nil
  end
end
