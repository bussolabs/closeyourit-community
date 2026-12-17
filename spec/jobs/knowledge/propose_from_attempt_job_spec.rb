# frozen_string_literal: true

require "rails_helper"

RSpec.describe Knowledge::ProposeFromAttemptJob do
  let(:attempt) { create(:agent_attempt, phase: "autopilot", status: :approved) }

  it "runs on the knowledge reviewer queue" do
    expect(described_class.new.queue_name).to eq("knowledge_review")
  end

  it "proposes for the attempt with its organization's settings" do
    allow(Knowledge::ProposeFromAttempt).to receive(:call) do
      expect(Current.organization).to eq(attempt.organization)
      Result.ok(nil)
    end

    described_class.perform_now(attempt_id: attempt.id)

    expect(Knowledge::ProposeFromAttempt).to have_received(:call).with(attempt:)
  end

  it "ignores an attempt that no longer exists" do
    allow(Knowledge::ProposeFromAttempt).to receive(:call)

    described_class.perform_now(attempt_id: SecureRandom.uuid)

    expect(Knowledge::ProposeFromAttempt).not_to have_received(:call)
  end

  it "retries while the AI server is unavailable" do
    error = AppError.new("down", code: Knowledge::ReviewPage::UNAVAILABLE_CODE, status: :service_unavailable)
    allow(Knowledge::ProposeFromAttempt).to receive(:call).and_return(Result.err(error))

    expect { described_class.perform_now(attempt_id: attempt.id) }.to have_enqueued_job(described_class)
  end
end
