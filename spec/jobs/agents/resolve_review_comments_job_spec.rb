# frozen_string_literal: true

require "rails_helper"

# CYRA-1136 — the resolution runs apart from the delivery, and a GitHub outage is retried.
RSpec.describe Agents::ResolveReviewCommentsJob do
  it "resolves the threads of the given attempt" do
    allow(Agents::ReviewComments::Resolve).to receive(:call).and_return(Result.ok(1))

    described_class.perform_now("attempt-id")

    expect(Agents::ReviewComments::Resolve).to have_received(:call).with(attempt_id: "attempt-id")
  end
end
