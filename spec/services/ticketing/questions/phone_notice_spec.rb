# frozen_string_literal: true

require "rails_helper"

# CYRA-1137 — an agent's question starts a phone notice when asked, and withdraws it when settled.
RSpec.describe "Phone notice of an agent's question" do
  include ActiveJob::TestHelper

  let(:organization) { create(:organization) }
  let(:project) { create(:project, organization:) }
  let(:ticket) { create(:ticket, organization:, project:, with_agent_workflow: true) }
  let(:person) do
    create(:account).tap { |account| create(:membership, account:, organization:, role: :member) }
  end

  it "an agent's question writes its timeline row and starts the notice to the followers" do
    author = Accounts::Service::Create.call(organization:, name: "Host SA", project_ids: [ project.id ]).value
    attempt = create(:agent_attempt, organization:, workflow: ticket.agent_workflow, service_account: author, phase: "triage")

    expect do
      Agents::Clarifications::Ask.call(workflow: ticket.agent_workflow, attempt:, author:,
                                       questions: [ "Quale pagina deve vedere il cliente?" ])
    end.to have_enqueued_job(Ticketing::NotifyJob)

    event = ticket.events.find_by!(action: "question_asked")
    expect(event.data).to include("origin" => "agent", "question_id" => ticket.questions.sole.id)
  end

  it "answering an agent's question withdraws its notice from the phones" do
    question = create(:ticket_question, :from_agent, ticket:, organization:, author: person)

    expect { Ticketing::Questions::Answer.call(question:, author: person, body: "La pagina dei prezzi.") }
      .to have_enqueued_job(PushNotifications::WithdrawQuestionJob).with(question_id: question.id)
  end

  it "withdrawing an agent's question withdraws its notice too" do
    question = create(:ticket_question, :from_agent, ticket:, organization:, author: person)

    expect { Ticketing::Questions::Close.call(question:, actor: person) }
      .to have_enqueued_job(PushNotifications::WithdrawQuestionJob).with(question_id: question.id)
  end

  it "a person's question has nothing on the phones to withdraw" do
    question = create(:ticket_question, ticket:, organization:, author: person)

    expect { Ticketing::Questions::Answer.call(question:, author: person, body: "Sì.") }
      .not_to have_enqueued_job(PushNotifications::WithdrawQuestionJob)
  end
end
