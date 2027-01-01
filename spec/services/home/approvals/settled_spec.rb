# frozen_string_literal: true

require "rails_helper"

# CYRA-325 — what became of a request a link points to and the queue no longer has.
RSpec.describe Home::Approvals::Settled, type: :service do
  let(:organization) { create(:organization) }
  let(:account) { create(:account) }
  let(:project) { create(:project, organization:) }
  let(:ticket) { create(:ticket, organization:, project:) }

  before { create(:membership, account:, organization:, role: :owner) }

  def call(key)
    described_class.call(account:, organization:, visible_projects: organization.projects,
                         visible_tickets: organization.tickets, key:)
  end

  describe "a review" do
    it "is read from the history of the ticket" do
      event = Ticketing::Event.create!(organization:, ticket:, actor: account, actor_name: "Who Decided",
                                       action: "review_approved")

      expect(call("review:#{ticket.id}"))
        .to have_attributes(documented?: true, ticket:, actor_name: "Who Decided", at: event.created_at)
    end

    it "without a decision in the history says only that it is no longer in the queue" do
      expect(call("review:#{ticket.id}")).to have_attributes(documented?: false, ticket:)
    end

    it "I do not see looks like one that does not exist" do
      elsewhere = create(:project, organization: create(:organization))
      foreign = create(:ticket, organization: elsewhere.organization, project: elsewhere)

      expect(call("review:#{foreign.id}")).to have_attributes(documented?: false, ticket: nil)
    end
  end

  describe "a secret change" do
    it "says who decided and when" do
      request = create(:secret_change_request, project:, organization:, decided_at: 1.hour.ago, decided_by: account)

      expect(call("secret_change:#{request.id}"))
        .to have_attributes(documented?: true, actor_name: account.name, at: be_within(1.second).of(request.decided_at))
    end

    it "of a removed account keeps the date without a name" do
      request = create(:secret_change_request, project:, organization:, decided_at: 1.hour.ago, decided_by: create(:account))
      # Removing the account clears the foreign key: this is the state it leaves.
      request.update_column(:decided_by_id, nil)

      expect(call("secret_change:#{request.id}")).to have_attributes(documented?: true, actor_name: nil)
    end

    it "that does not exist, or of a project I do not see, says nothing" do
      elsewhere = create(:secret_change_request, decided_at: 1.hour.ago, decided_by: create(:account))

      expect(call("secret_change:#{SecureRandom.uuid}").documented?).to be(false)
      expect(call("secret_change:#{elsewhere.id}").documented?).to be(false)
    end
  end

  # The links to the cards of the machines are still around: they get an answer, not an error. CYRA-1512
  it "answers a link of a retired kind with a request that is no longer in the queue" do
    %w[agent_plan clarification].each do |kind|
      expect(call("#{kind}:#{SecureRandom.uuid}")).to have_attributes(documented?: false, ticket: nil), kind
    end
  end

  it "is nil on a malformed key and on a made-up kind" do
    expect(call("not-a-key")).to be_nil
    expect(call("made-up:#{SecureRandom.uuid}")).to be_nil
    expect(call("review:")).to be_nil
  end
end
