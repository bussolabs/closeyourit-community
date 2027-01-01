# frozen_string_literal: true

require "rails_helper"

RSpec.describe Home::Approvals::Decide do
  let(:organization) { create(:organization) }
  let(:account) { create(:account) }
  let!(:membership) { create(:membership, account:, organization:, role: :owner) }
  let(:project) { create(:project, organization:) }
  let(:visible_projects) { Projects::Project.where(id: project.id) }
  let(:visible_tickets) { Ticketing::Ticket.where(project_id: visible_projects.select(:id)) }
  let(:review_status) { create(:ticket_status, :in_review, organization:) }
  let(:ticket) { create(:ticket, organization:, project:, status: review_status, reviewer: account) }
  let(:key) { "review:#{ticket.id}" }

  def decide(decision, text: nil, key: self.key, as: account)
    described_class.call(account: as, organization:, visible_projects:, visible_tickets:, key:, decision:, text:)
  end

  describe "what cannot be decided" do
    it "is not found on an unknown kind and on a ticket I do not see" do
      elsewhere = create(:project, organization: create(:organization))
      foreign = create(:ticket, organization: elsewhere.organization, project: elsewhere)

      expect(decide(:approve, key: "made-up:#{SecureRandom.uuid}").error.code).to eq("R404-APPROVAL-001")
      expect(decide(:approve, key: "review:#{foreign.id}").error.code).to eq("R404-APPROVAL-001")
    end

    it "is forbidden when the card does not offer that decision" do
      reviewer = create(:account)
      create(:membership, account: reviewer, organization:, role: :member)
      create(:project_membership, account: reviewer, project:)
      ticket.update!(reviewer:)

      expect(decide(:approve, as: reviewer).error).to have_attributes(code: "R403-APPROVAL-001", status: :forbidden)
      expect(ticket.reload.status).to eq(review_status)
    end

    # The decisions that left with the machines are unknown like any other word: old commands still send them.
    # CYRA-1512
    it "is refused on a decision that does not exist, or no longer does" do
      %w[made-up reply reassess retry cancel].each do |decision|
        expect(decide(decision, text: "Some words").error.code).to eq("R422-APPROVAL-001"), decision
      end
      expect(ticket.comments).to be_empty
    end
  end

  describe "approve" do
    let!(:done) { create(:ticket_status, :done, organization:) }

    it "closes the ticket, and without a note leaves no comment" do
      expect(decide(:approve)).to be_ok
      expect(ticket.reload.status).to eq(done)
      expect(ticket.comments).to be_empty
    end

    it "writes the note as a comment on the ticket" do
      expect(decide(:approve, text: "Keep an eye on the system tests")).to be_ok
      expect(ticket.reload.status).to eq(done)
      expect(ticket.comments.pluck(:body)).to eq([ "Keep an eye on the system tests" ])
    end

    # The note is the only instruction given: when it cannot be written, nothing is decided.
    it "decides nothing when the note is refused" do
      allow(Ticketing::AddComment).to receive(:call).and_return(Result.err(AppError.new("No", code: "R422-COMMENT-001")))

      expect(decide(:approve, text: "A note").error.code).to eq("R422-COMMENT-001")
      expect(ticket.reload.status).to eq(review_status)
    end
  end

  describe "reject" do
    let!(:in_progress) { create(:ticket_status, :in_progress, organization:) }

    it "does nothing without a reason" do
      expect(decide(:reject).error.code).to eq("R422-APPROVAL-002")
      expect(ticket.reload.status).to eq(review_status)
    end

    it "takes the ticket back to work with the reason" do
      expect(decide(:reject, text: "The tests do not pass")).to be_ok
      expect(ticket.reload.status).to eq(in_progress)
      expect(ticket.events.find_by(action: "review_rejected").data["reason"]).to eq("The tests do not pass")
    end
  end

  describe "ask for details" do
    it "publishes the question in the discussion, marks it in the history and changes no status" do
      result = decide(:ask, text: "Why two tables and not one?")

      expect(result).to be_ok
      expect(ticket.comments.pluck(:body)).to eq([ "Why two tables and not one?" ])
      expect(ticket.events.find_by(action: described_class::ASK_ACTION).data["comment_id"]).to eq(result.value.id)
      expect(ticket.reload.status).to eq(review_status)
    end

    it "publishes nothing without a text" do
      expect(decide(:ask).error.code).to eq("R422-APPROVAL-003")
      expect(ticket.comments).to be_empty
    end
  end

  describe "secret changes" do
    let(:colleague) { create(:account) }
    let(:request) { create(:secret_change_request, project:, organization:, requested_by: colleague) }

    before { create(:membership, account: colleague, organization:, role: :member) }

    it "applies somebody else's request" do
      expect(decide(:approve, key: "secret_change:#{request.id}")).to be_ok
      expect(request.reload.status).to eq("applied")
    end

    it "rejects it with a reason" do
      expect(decide(:reject, key: "secret_change:#{request.id}").error.code).to eq("R422-APPROVAL-002")
      expect(decide(:reject, key: "secret_change:#{request.id}", text: "Not this value")).to be_ok
      expect(request.reload.status).to eq("rejected")
    end

    it "never decides one's own (four eyes)" do
      own = create(:secret_change_request, project:, organization:, requested_by: account)

      expect(decide(:approve, key: "secret_change:#{own.id}").error.code).to eq("R404-APPROVAL-001")
    end
  end
end
