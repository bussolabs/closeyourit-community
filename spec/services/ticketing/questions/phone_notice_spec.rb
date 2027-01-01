# frozen_string_literal: true

require "rails_helper"

# CYRA-1137 — a settled question of an agent takes its notice off the phones.
RSpec.describe "Phone notice of an agent's question" do
  include ActiveJob::TestHelper

  let(:organization) { create(:organization) }
  let(:project) { create(:project, organization:) }
  let(:ticket) { create(:ticket, organization:, project:) }
  let(:person) do
    create(:account).tap { |account| create(:membership, account:, organization:, role: :member) }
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
