# frozen_string_literal: true

require "rails_helper"

# CYRA-1137 — the phone channel inside the ticket notices: agent questions and finished work only.
RSpec.describe Ticketing::Notifications::DispatchEvent do
  let(:organization) { create(:organization) }
  let(:project) { create(:project, organization: organization) }
  let(:agent) { member }
  let(:reporter) { member }
  let(:follower) { member }
  let(:ticket) { create(:ticket, organization: organization, project: project, reporter: reporter) }

  def member(role: :member, access: true)
    create(:account).tap do |account|
      create(:membership, account:, organization:, role:)
      create(:project_membership, account:, project:) if access
    end
  end

  def question_event(question)
    create(:ticket_event, ticket: ticket, actor: question.author, action: "question_asked",
                          data: { "question_id" => question.id, "blocking" => true, "origin" => question.origin })
  end

  def rows(account, via)
    Alerting::Notification.where(account: account, via: via)
  end

  before do
    Ticketing::Subscription.ensure_for(ticket: ticket, account: follower, source: :manual)
    create(:push_device, account: follower)
    allow(PushNotifications::Send).to receive(:call).and_return(Result.ok({ sent: 1 }))
  end

  describe "an agent's question" do
    let(:question) { create(:ticket_question, :from_agent, ticket: ticket, author: agent, organization: organization) }

    it "reaches the follower's phone with the code only, and the bell" do
      described_class.call(event: question_event(question))

      expect(rows(follower, :push).sole).to have_attributes(status: "sent", event_type: "ticket_question_asked")
      expect(rows(follower, :in_app)).to exist
      expect(PushNotifications::Send).to have_received(:call)
        .with(account: follower, message: having_attributes(title: ticket.code, data: include("question_id" => question.id)))
    end

    it "with the phone turned off, only the bell and the other channels remain" do
      create(:alerting_preference, account: follower, organization: organization, push_enabled: false)

      described_class.call(event: question_event(question))

      expect(rows(follower, :push)).not_to exist
      expect(rows(follower, :in_app)).to exist
      expect(PushNotifications::Send).not_to have_received(:call)
    end

    it "with only the questions switch off, the phone gets nothing for questions" do
      create(:alerting_preference, account: follower, organization: organization, push_questions_enabled: false)

      described_class.call(event: question_event(question))

      expect(rows(follower, :push)).not_to exist
    end

    it "does not notify a subscribed member without project access" do
      outsider = member(access: false)
      Ticketing::Subscription.ensure_for(ticket:, account: outsider, source: :manual)
      create(:push_device, account: outsider)

      described_class.call(event: question_event(question))

      expect(rows(follower, :push)).to exist
      expect(Alerting::Notification.where(account: outsider)).not_to exist
    end

    it "does not tell a customer about a question reserved to the team" do
      customer = member(role: :customer)
      Ticketing::Subscription.ensure_for(ticket: ticket, account: customer, source: :manual)
      create(:push_device, account: customer)

      described_class.call(event: question_event(question))

      expect(Alerting::Notification.where(account: customer)).not_to exist
    end

    it "marks the row failed when no phone accepts it, without stopping the bell" do
      allow(PushNotifications::Send).to receive(:call).and_return(Result.err(AppError.new("x", code: "R502-PUSH-001")))

      described_class.call(event: question_event(question))

      expect(rows(follower, :push).sole.status).to eq("failed")
      expect(rows(follower, :in_app)).to exist
    end
  end

  it "a person's question stays on today's channels: no phone" do
    question = create(:ticket_question, ticket: ticket, author: reporter, organization: organization)

    described_class.call(event: question_event(question))

    expect(rows(follower, :push)).not_to exist
    expect(PushNotifications::Send).not_to have_received(:call)
  end

  describe "finished work" do
    let(:assignee) { member }

    before { ticket.update!(assignee: assignee) }

    it "reaches every follower, always including who opened the ticket and who works on it" do
      event = create(:ticket_event, ticket: ticket, actor: nil, actor_name: nil, action: "work_finished",
                                    data: { "via" => "release_observed" })

      described_class.call(event: event)

      [ follower, reporter, assignee ].each do |account|
        expect(rows(account, :in_app).where(event_type: :ticket_work_finished)).to exist
      end
      expect(rows(follower, :push).sole.event_type).to eq("ticket_work_finished")
    end

    it "is also told when the work turned out already done" do
      event = create(:ticket_event, ticket: ticket, actor: agent, action: "already_done",
                                    data: { "summary" => "Done", "sources" => [ "app/x.rb" ] })

      described_class.call(event: event)

      expect(rows(reporter, :in_app).where(event_type: :ticket_work_finished)).to exist
    end

    it "respects the finished work switch" do
      create(:alerting_preference, account: follower, organization: organization, push_work_finished_enabled: false)
      event = create(:ticket_event, ticket: ticket, actor: nil, actor_name: nil, action: "work_finished",
                                    data: { "via" => "marked_released" })

      described_class.call(event: event)

      expect(rows(follower, :push)).not_to exist
      expect(rows(follower, :in_app)).to exist
    end
  end
end
