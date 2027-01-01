# frozen_string_literal: true

require "rails_helper"

RSpec.describe Home::Approvals::BulkApprove do
  let(:organization) { create(:organization) }
  let(:account) { create(:account) }
  let!(:membership) { create(:membership, account:, organization:, role: :owner) }
  let(:project) { create(:project, organization:) }
  let(:visible_projects) { Projects::Project.where(id: project.id) }
  let(:visible_tickets) { Ticketing::Ticket.where(project_id: visible_projects.select(:id)) }
  let(:review_status) { create(:ticket_status, :in_review, organization:) }
  let!(:done) { create(:ticket_status, :done, organization:) }

  def bulk(keys, as: account)
    described_class.call(account: as, organization:, visible_projects:, visible_tickets:, keys:)
  end

  def create_review(**attributes)
    create(:ticket, organization:, project:, status: review_status, reviewer: account, **attributes)
  end

  def key(ticket) = "review:#{ticket.id}"

  describe "approving more cards" do
    it "approves both kinds together and counts them" do
      ticket = create_review
      request = create(:secret_change_request, project:, organization:, requested_by: create(:account))

      result = bulk([ key(ticket), "secret_change:#{request.id}" ])

      expect(result).to be_ok
      expect(result.value).to have_attributes(approved: 2, skipped: 0, failed: 0)
      expect(ticket.reload.status).to eq(done)
      expect(request.reload.status).to eq("applied")
    end

    it "leaves no comment: a selection carries no note" do
      ticket = create_review

      bulk([ key(ticket) ])

      expect(ticket.comments).to be_empty
    end

    it "counts a repeated key once" do
      ticket = create_review

      expect(bulk([ key(ticket), key(ticket) ]).value).to have_attributes(approved: 1, skipped: 0)
    end
  end

  describe "cards that do not enter the selection" do
    it "skips the review of who cannot edit the ticket" do
      member = create(:account)
      create(:membership, account: member, organization:, role: :member)
      create(:project_membership, account: member, project:)
      ticket = create_review(reviewer: member)

      expect(bulk([ key(ticket) ], as: member).value).to have_attributes(approved: 0, skipped: 1)
      expect(ticket.reload.status).to eq(review_status)
    end

    # Anti-BOLA: a card that is not mine does not exist. It is dropped, it does not answer 403.
    it "skips a key outside the visible scopes and leaves its record alone" do
      elsewhere = create(:project, organization: create(:organization))
      foreign_status = create(:ticket_status, :in_review, organization: elsewhere.organization)
      ticket = create(:ticket, organization: elsewhere.organization, project: elsewhere, status: foreign_status)

      expect(bulk([ key(ticket) ]).value.skipped).to eq(1)
      expect(ticket.reload.status).to eq(foreign_status)
    end

    # A selection made before the machines left can still send their keys. CYRA-1512
    it "skips an unknown or retired kind" do
      keys = %w[made-up agent_plan clarification].map { |kind| "#{kind}:#{SecureRandom.uuid}" }

      expect(bulk(keys).value).to have_attributes(approved: 0, skipped: 3)
    end
  end

  describe "when a card fails" do
    let(:good) { create_review }
    let(:bad) { create_review }

    # Best effort, never one transaction: the services notify and broadcast as already committed, and a card gone
    # wrong must not undo the ones that passed.
    it "keeps the others and reports the failure" do
      create(:ticket_dependency, ticket: bad, blocker: create(:ticket, organization:, project:))

      result = bulk([ key(good), key(bad) ])

      expect(result.value).to have_attributes(approved: 1, failed: 1)
      expect(result.value.failures.first.key).to eq(key(bad))
      expect(good.reload.status).to eq(done)
      expect(bad.reload.status).to eq(review_status)
    end

    # CYRA-289 — a service can also RAISE: the request must not end there, or who looks at the error page cannot
    # know which cards had already passed.
    it "survives an exception, whose detail stays in the log" do
      allow(Home::Approvals::Decide).to receive(:call).and_call_original
      allow(Home::Approvals::Decide).to receive(:call).with(hash_including(key: key(bad)))
                                                      .and_raise(ActiveRecord::StatementTimeout, "database is locked")

      result = bulk([ key(bad), key(good) ])

      expect(result).to be_ok
      expect(result.value).to have_attributes(approved: 1, failed: 1)
      expect(result.value.failures.first)
        .to have_attributes(key: key(bad), message: I18n.t("member.approvals.errors.card_failed"))
      expect(good.reload.status).to eq(done)
    end
  end

  describe "a payload out of measure" do
    it "does nothing without a key and says so" do
      expect(bulk([ "", nil ]).error.code).to eq("R422-APPROVAL-004")
    end

    it "refuses past the cap instead of cutting in silence" do
      keys = Array.new(described_class::MAX_KEYS + 1) { "review:#{SecureRandom.uuid}" }

      expect(bulk(keys).error.code).to eq("R422-APPROVAL-005")
    end
  end
end
