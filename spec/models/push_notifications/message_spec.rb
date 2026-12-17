# frozen_string_literal: true

require "rails_helper"

RSpec.describe PushNotifications::Message do
  it "sends the approval round separately from the question used to withdraw a notification" do
    round = create(:agent_clarification)
    question = round.questions.first
    notification = described_class.ticket(kind: "question_asked", ticket: question.ticket, question:)
    expect(notification.apns_payload).to include("round_id" => round.id, "question_id" => question.id)
    expect(notification.fcm_message("test").dig("message", "data", "round_id")).to eq(round.id)
    expect(notification.apns_payload).not_to have_key("organization_id")
  end

  let(:ticket) { create(:ticket, title: "Customer password reset leaks the old password") }
  let(:question) { create(:ticket_question, :from_agent, ticket: ticket, body: "Can I read the payroll table?") }

  describe ".ticket" do
    subject(:message) { described_class.ticket(kind: "question_asked", ticket: ticket, question: question) }

    it "carries only the ticket code and a fixed sentence, never the question or the ticket text" do
      payload = [ message.apns_payload.to_json, message.fcm_message("token").to_json ].join

      expect(message.title).to eq(ticket.code)
      expect(message.body).to eq(I18n.t("push_notifications.messages.question_asked"))
      expect(payload).not_to include("payroll", "password")
      expect(message.data).to include("ticket_code" => ticket.code, "question_id" => question.id, "kind" => "question_asked")
    end

    it "stays under 3000 bytes" do
      expect(message).to be_within_limit
      expect(message.apns_payload.to_json.bytesize).to be < 3000
    end

    it "is a visible, high priority notification" do
      expect(message.apns_payload["aps"]).to include("alert" => { "title" => ticket.code, "body" => message.body })
      expect(message.fcm_message("t")["message"]).to include("notification", "android" => include("priority" => "high"))
    end
  end

  describe ".withdraw_question" do
    subject(:message) { described_class.withdraw_question(question: question) }

    it "is invisible: no alert, no sound, no notification block" do
      expect(message).to be_silent
      expect(message.apns_payload["aps"]).to eq("content-available" => 1)
      expect(message.fcm_message("t")["message"]).not_to have_key("notification")
      expect(message.data).to include("kind" => "question_settled", "question_id" => question.id)
    end

    it "shares the collapse key of the notification it withdraws" do
      asked = described_class.ticket(kind: "question_asked", ticket: ticket, question: question)

      expect(message.collapse_id).to eq(asked.collapse_id)
    end
  end

  it "is not within the limit when the data grows past 3000 bytes" do
    message = described_class.new(kind: "question_asked", title: "X-1", body: "x", data: { "padding" => "a" * 3000 })

    expect(message).not_to be_within_limit
  end
end
