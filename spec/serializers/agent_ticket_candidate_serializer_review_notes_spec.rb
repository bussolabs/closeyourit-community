# frozen_string_literal: true

require "rails_helper"

# CYRA-1135 — a person's notes on delivered lines leave with the rejection for rework and reach the machine
# on the next round as one finding, next to the reason, inside the block it reads as data.
RSpec.describe AgentTicketCandidateSerializer, "review notes" do
  let(:organization) { create(:organization) }
  let(:project) { create(:project, organization:) }
  let(:in_review) { create(:ticket_status, :in_review, organization:, position: 2) }
  let!(:in_progress) { create(:ticket_status, :in_progress, organization:, position: 1) }
  let(:ticket) { create(:ticket, organization:, project:, status: in_review, with_agent_workflow: true) }
  let(:workflow) { ticket.agent_workflow }
  let(:author) { create(:account).tap { |account| create(:membership, account:, organization:, role: :owner) } }
  let(:notes_title) { /\AA person left \d+ notes? on lines of the delivered code\z/ }

  before do
    now = Time.current
    workflow.update!(triage_started_at: now, triaged_at: now, planned_at: now, approved_at: now,
                     autopilot_started_at: now, autopilot_completed_at: now)
    create(:agent_attempt, organization:, workflow:, phase: "autopilot", status: "approved",
                           review_status: "accepted", created_at: 10.minutes.ago)
  end

  def reject!(mode: :rework)
    result = Ticketing::RejectReview.call(organization:, ticket: ticket.reload, reason: "Two things to fix.",
                                          actor: author, mode:)
    expect(result).to be_ok
  end

  def findings
    described_class.new(ticket.reload).as_json.dig("workflow", :rework, :findings) || []
  end

  def notes_finding = findings.find { |finding| finding[:title].match?(notes_title) }

  def note!(**attributes)
    create(:ticket_review_note, ticket:, author:, **attributes)
  end

  # AC-2, AC-5: two notes, sent back to work — the next round receives both with file and lines.
  it "carries the notes of the rejection with file, lines and text, as one finding after the reason" do
    note!(path: "app/a.rb", start_line: 3, end_line: 7, body: "Split it.")
    note!(path: "app/b.rb", start_line: 1, end_line: 1, body: "Rename.")

    reject!

    expect(findings.pluck(:title)).to eq([ "A person rejected the delivery and asked for this change",
                                           "A person left 2 notes on lines of the delivered code" ])
    detail = notes_finding[:detail]
    expect(detail).to include("- app/a.rb, lines 3-7 (code #{'d' * 12}): Split it.")
    expect(detail).to include("- app/b.rb, line 1 (code #{'d' * 12}): Rename.")
    expect(notes_finding[:severity]).to eq("major")
  end

  # AC-2: sent at the rejection; an edit puts the note back among those to send.
  it "marks the notes sent at the rejection, and an edited one goes back to send" do
    note = note!
    reject!

    expect(note.reload).to be_sent
    note.update!(body: "Changed my mind: keep it.")

    expect(note.reload).not_to be_sent
  end

  # AC-12: a note deleted before the rejection does not travel.
  it "does not carry a note deleted before the rejection" do
    kept = note!(body: "Keep this one.")
    note!(body: "Delete this one.").destroy!

    reject!

    expect(notes_finding[:title]).to eq("A person left 1 note on lines of the delivered code")
    expect(notes_finding[:detail]).to include(kept.body)
    expect(notes_finding[:detail]).not_to include("Delete this one.")
  end

  # AC-10: set aside for a person — nothing leaves, nothing restarts.
  it "carries nothing when the rejection is set aside for a person" do
    note = note!

    reject!(mode: :hold)

    expect(findings).to be_empty
    expect(note.reload).not_to be_sent
  end

  it "does not carry again the notes of an earlier rejection" do
    note!(body: "First round.")
    reject!
    create(:agent_attempt, organization:, workflow:, phase: "autopilot", status: "approved",
                           review_status: "accepted", created_at: 1.minute.from_now)
    workflow.update!(autopilot_started_at: 1.minute.from_now, autopilot_completed_at: 2.minutes.from_now)
    ticket.update!(status: in_review)
    travel 5.minutes

    note!(body: "Second round.")
    reject!

    expect(notes_finding[:detail]).to include("Second round.")
    expect(notes_finding[:detail]).not_to include("First round.")
  end

  # R-3: many long notes — the finding stays within its cap and says how many did not fit.
  it "caps the notes in total and counts the ones left out" do
    body = "x" * Ticketing::Constants::REVIEW_NOTE_MAX_CHARS
    allow_n_plus_one { 10.times { |i| note!(start_line: i + 1, end_line: i + 1, body:) } }

    reject!

    detail = notes_finding[:detail]
    expect(detail.length).to be <= described_class::REVIEW_NOTES_DETAIL_LIMIT + 200
    expect(detail).to match(/… and \d+ more notes that do not fit here/)
  end

  it "keeps the notes within the findings the automator reads" do
    attempt = workflow.attempts.last
    review = { "findings" => Array.new(12) { |i| { "severity" => "major", "title" => "Bug #{i}", "detail" => "Fix" } } }
    # A finished attempt is immutable audit: the fixture writes its columns directly.
    attempt.update_columns(status: "review_failed", review_status: "changes_requested", review:)
    note!

    reject!

    expect(findings.size).to eq(described_class::REWORK_FINDINGS_LIMIT)
    expect(findings.last[:title]).to match(notes_title)
  end

  it "adds nothing when there are no notes" do
    reject!

    expect(findings.pluck(:title)).to eq([ "A person rejected the delivery and asked for this change" ])
    expect(described_class.new(ticket).as_json.fetch("workflow")).not_to have_key(:review_notes)
  end
end
