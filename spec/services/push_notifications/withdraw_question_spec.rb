# frozen_string_literal: true

require "rails_helper"

RSpec.describe PushNotifications::WithdrawQuestion do
  let(:organization) { create(:organization) }
  let(:reporter) do
    create(:account).tap { |account| create(:membership, account:, organization:, role: :owner) }
  end
  let(:ticket) { create(:ticket, organization:, reporter:) }
  let(:follower) do
    create(:account).tap { |account| create(:membership, account: account, organization: organization, role: :member) }
  end

  before { allow(PushNotifications::Send).to receive(:call).and_return(Result.ok({})) }

  it "sends the invisible message to the phones of whoever follows the ticket, reporter included" do
    question = create(:ticket_question, :from_agent, ticket: ticket, organization: organization)
    Ticketing::Subscription.ensure_for(ticket: ticket, account: follower, source: :manual)
    create(:project_membership, account: follower, project: ticket.project)
    create(:push_device, account: follower)
    create(:push_device, account: ticket.reporter)
    create(:account).then { |stranger| create(:push_device, account: stranger) }

    expect(described_class.call(question: question).value).to eq(2)
    expect(PushNotifications::Send).to have_received(:call).twice
    expect(PushNotifications::Send).to have_received(:call)
      .with(account: follower, message: having_attributes(kind: "question_settled", silent?: true))
  end

  it "withholds ticket identifiers from followers who cannot see the project" do
    question = create(:ticket_question, :from_agent, ticket:, organization:)
    Ticketing::Subscription.ensure_for(ticket:, account: follower, source: :manual)
    create(:push_device, account: follower)

    expect(described_class.call(question:).value).to eq(0)
    expect(PushNotifications::Send).not_to have_received(:call)
  end

  it "withholds internal question identifiers from customers with project access" do
    question = create(:ticket_question, :from_agent, ticket:, organization:, audience: :internal)
    customer = create(:account)
    create(:membership, account: customer, organization:, role: :customer)
    create(:project_membership, account: customer, project: ticket.project)
    Ticketing::Subscription.ensure_for(ticket:, account: customer, source: :manual)
    create(:push_device, account: customer)

    expect(described_class.call(question:).value).to eq(0)
    expect(PushNotifications::Send).not_to have_received(:call)
  end

  it "does nothing for a question a person asked: it never reached a phone" do
    question = create(:ticket_question, ticket: ticket, organization: organization)
    create(:push_device, account: ticket.reporter)

    expect(described_class.call(question: question).value).to eq(0)
    expect(PushNotifications::Send).not_to have_received(:call)
  end
end
