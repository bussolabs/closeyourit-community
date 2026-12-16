# frozen_string_literal: true

require "rails_helper"

# CYRA-1136 — the ticked GitHub review threads go back to the autopilot, like a rejection in rework mode.
RSpec.describe Ticketing::SendReviewComments do
  let(:org) { create(:organization) }
  let(:project) { create(:project, organization: org) }
  let(:in_review) { create(:ticket_status, :in_review, organization: org, position: 2) }
  let!(:in_progress) { create(:ticket_status, :in_progress, organization: org, position: 1) }
  let(:ticket) { create(:ticket, organization: org, project:, status: in_review, with_agent_workflow: true) }
  let(:workflow) { ticket.agent_workflow }
  let(:repository) { create(:github_repository, project:, full_name: "bussolabs/app") }
  let(:pull_request) { create(:github_pull_request, repository:, ticket:, number: 42) }
  let(:threads) do
    [
      { id: "T1", path: "app/a.rb", line: 3, resolved: false, outdated: false, author: "alice", body: "Rename this", url: "u1" },
      { id: "T2", path: "app/b.rb", line: 9, resolved: false, outdated: true, author: "bob", body: "Add a test", url: "u2" },
      { id: "T3", path: "app/c.rb", line: 1, resolved: false, outdated: false, author: "carol", body: "Not now", url: "u3" }
    ]
  end
  let(:reader) { reader_returning(Result.ok(Ticketing::Github::ReviewThreads::Reading.new(pull_request:, threads:))) }

  before do
    now = Time.current
    workflow.update!(triage_started_at: now, triaged_at: now, planned_at: now, approved_at: now,
                     autopilot_started_at: now, autopilot_completed_at: now)
  end

  def reader_returning(result)
    Class.new { define_singleton_method(:call) { |**| result } }
  end

  def send_threads(ids, **overrides)
    described_class.call(**{ organization: org, ticket:, thread_ids: ids, actor: ticket.reporter, reader: }.merge(overrides))
  end

  it "copies only the chosen threads and queues the autopilot again" do
    expect(send_threads(%w[T1 T2])).to be_ok

    rows = workflow.review_comments.order(:thread_id)
    expect(rows.map(&:thread_id)).to eq(%w[T1 T2])
    expect(rows.first).to have_attributes(path: "app/a.rb", line: 3, author_login: "alice", body: "Rename this",
                                          repository_full_name: "bussolabs/app", pull_number: 42,
                                          sent_by: ticket.reporter, attempt_id: nil)
    expect(rows.last.outdated).to be(true)
    expect(ticket.reload.status).to eq(in_progress)
    expect(workflow.reload.ready_execution_phase).to eq("autopilot")
  end

  it "records the send as a review rejection in rework mode" do
    send_threads(%w[T1])

    event = ticket.events.find_by(action: "review_rejected")
    expect(event.data["mode"]).to eq("rework")
  end

  it "refuses an empty choice" do
    result = send_threads([])

    expect(result.error.code).to eq("R422-TICKET-035")
    expect(workflow.review_comments).to be_empty
  end

  it "refuses more than the limit at once" do
    result = send_threads((1..described_class::LIMIT + 1).map { "T#{it}" })

    expect(result.error.code).to eq("R422-TICKET-035")
  end

  it "refuses a thread that is no longer open on GitHub, and sends nothing" do
    result = send_threads(%w[T1 GONE])

    expect(result.error.code).to eq("R409-GITHUB-017")
    expect(workflow.review_comments).to be_empty
    expect(ticket.reload.status).to eq(in_review)
  end

  it "refuses when the delivered work does not wait for a decision" do
    workflow.update!(autopilot_approved_at: Time.current)

    expect(send_threads(%w[T1]).error.code).to eq("R409-TICKET-031")
  end

  it "passes on GitHub not answering, and changes nothing" do
    failing = reader_returning(Result.err(AppError.new("down", code: "R502-GITHUB-013")))

    result = send_threads(%w[T1], reader: failing)

    expect(result.error.code).to eq("R502-GITHUB-013")
    expect(workflow.review_comments).to be_empty
    expect(workflow.reload.autopilot_completed_at).to be_present
  end

  it "removes the copied rows when the rejection itself is refused" do
    ticket.update_columns(status_id: in_progress.id)

    result = send_threads(%w[T1])

    expect(result).to be_err
    expect(workflow.review_comments).to be_empty
  end

  it "leaves the ticket untouched if the encoded selection exceeds the agent budget" do
    selected = 10.times.map { |i| threads.first.merge(id: "T#{i}", path: "<" * 512, body: "&" * 600) }
    source = reader_returning(Result.ok(Ticketing::Github::ReviewThreads::Reading.new(pull_request:, threads: selected)))

    result = send_threads(selected.pluck(:id), reader: source)
    expect(result).to be_err
    expect(workflow.review_comments).to be_empty
    expect(ticket.reload.status).to eq(in_review)
  end

  it "does not requeue if the pull request changed while GitHub was responding" do
    pull_request
    create(:github_pull_request, repository:, ticket:, number: 43, created_at: 1.minute.from_now)

    expect(send_threads(%w[T1])).to be_err
    expect(workflow.review_comments).to be_empty
    expect(ticket.reload.status).to eq(in_review)
  end
end
