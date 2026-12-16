# frozen_string_literal: true

require "rails_helper"

# CYRA-1136 — only the threads an accepted delivery addressed are resolved on GitHub.
RSpec.describe Agents::ReviewComments::Resolve do
  let(:project) { create(:project) }
  let!(:repository) { create(:github_repository, project:) }
  let(:ticket) { create(:ticket, organization: project.organization, project:, with_agent_workflow: true) }
  let(:workflow) { ticket.agent_workflow }
  let(:attempt) { create(:agent_attempt, organization: project.organization, workflow:) }
  let(:client) { instance_double(Github::Client) }

  def comment(thread_id, attempt: self.attempt)
    Agents::ReviewComment.create!(workflow:, attempt:, thread_id:, repository_full_name: repository.full_name,
                                  pull_number: 7, body: "Fix #{thread_id}")
  end

  it "resolves the threads of that attempt and leaves the others open" do
    sent = [ comment("T1"), comment("T2") ]
    other = comment("T3", attempt: nil)
    allow(client).to receive(:resolve_review_thread).and_return(true)

    result = described_class.call(attempt_id: attempt.id, client:)

    expect(result.value).to eq(2)
    expect(client).to have_received(:resolve_review_thread).with(repository.github_installation_id, "T1")
    expect(client).to have_received(:resolve_review_thread).with(repository.github_installation_id, "T2")
    expect(client).not_to have_received(:resolve_review_thread).with(anything, "T3")
    expect(sent.map { it.reload.resolved_at }).to all(be_present)
    expect(other.reload.resolved_at).to be_nil
  end

  it "raises on GitHub not answering so the job retries, keeping what it already resolved" do
    done = comment("T1")
    failing = comment("T2")
    allow(client).to receive(:resolve_review_thread).with(anything, "T1").and_return(true)
    allow(client).to receive(:resolve_review_thread).with(anything, "T2")
                                                    .and_raise(Github::Client::Error.new("down", code: "R502-GITHUB-001"))

    expect { described_class.call(attempt_id: attempt.id, client:) }.to raise_error(Github::Client::Error)
    expect(done.reload.resolved_at).to be_present
    expect(failing.reload).to have_attributes(resolved_at: nil, resolve_error_code: "R502-GITHUB-001")
  end

  it "does not try again a thread GitHub says is gone" do
    gone = comment("T1")
    allow(client).to receive(:resolve_review_thread)
      .and_raise(Github::Client::Error.new("gone", code: "R404-GITHUB-010", status: :not_found))

    expect(described_class.call(attempt_id: attempt.id, client:).value).to eq(0)
    expect(gone.reload.resolve_error_code).to eq("R404-GITHUB-010")

    described_class.call(attempt_id: attempt.id, client:)
    expect(client).to have_received(:resolve_review_thread).once
  end

  it "keeps the thread open if GitHub does not confirm resolution" do
    row = comment("T1")
    allow(client).to receive(:resolve_review_thread).and_return(false)

    expect { described_class.call(attempt_id: attempt.id, client:) }.to raise_error(Github::Client::Error)
    expect(row.reload.resolved_at).to be_nil
  end

  it "does not resolve a thread in a different repository" do
    row = comment("T1")
    row.update!(repository_full_name: "other/app")
    expect(client).not_to receive(:resolve_review_thread)

    expect(described_class.call(attempt_id: attempt.id, client:).value).to eq(0)
    expect(row.reload.resolved_at).to be_nil
  end
end
