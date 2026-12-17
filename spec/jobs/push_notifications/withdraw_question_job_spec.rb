# frozen_string_literal: true

require "rails_helper"

RSpec.describe PushNotifications::WithdrawQuestionJob, type: :job do
  it "withdraws the notice of the question it is given" do
    question = create(:ticket_question, :from_agent)
    allow(PushNotifications::WithdrawQuestion).to receive(:call)

    described_class.perform_now(question_id: question.id)

    expect(PushNotifications::WithdrawQuestion).to have_received(:call).with(question: question)
  end

  it "is a no-op when the question is gone" do
    allow(PushNotifications::WithdrawQuestion).to receive(:call)

    described_class.perform_now(question_id: SecureRandom.uuid)

    expect(PushNotifications::WithdrawQuestion).not_to have_received(:call)
  end
end
