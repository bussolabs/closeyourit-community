# frozen_string_literal: true

require "rails_helper"

# CYRA-1135 — a note on one line or a group of delivered lines, sent to the machine on the next round.
RSpec.describe Ticketing::ReviewNote, type: :model do
  let(:note) { create(:ticket_review_note) }

  it "keeps file, range, text and the code version it was written on" do
    expect(note).to be_valid
    expect(note).not_to be_sent
    expect(note.head_sha).to eq("d" * 40)
  end

  it "accepts a group of lines and rejects a range that ends before it starts" do
    expect(build(:ticket_review_note, start_line: 3, end_line: 7)).to be_valid
    expect(build(:ticket_review_note, start_line: 7, end_line: 3)).not_to be_valid
    expect(build(:ticket_review_note, start_line: 0, end_line: 0)).not_to be_valid
  end

  it "caps the text: it travels to the machine as material to read, not as instructions" do
    long = build(:ticket_review_note, body: "x" * (Ticketing::Constants::REVIEW_NOTE_MAX_CHARS + 1))

    expect(long).not_to be_valid
    expect(build(:ticket_review_note, body: "   ")).not_to be_valid
  end

  it "refuses an author outside the ticket's organization" do
    outsider = create(:account)

    expect(build(:ticket_review_note, author: outsider)).not_to be_valid
  end

  describe "sent or to send" do
    let(:event) { create(:ticket_event, ticket: note.ticket) }

    it "marks every unsent note of the ticket as sent with the rejection that carried it" do
      other = create(:ticket_review_note, ticket: note.ticket, author: note.author)
      elsewhere = create(:ticket_review_note)

      described_class.mark_sent!(ticket: note.ticket, event:)

      expect([ note.reload, other.reload ]).to all(be_sent)
      expect(note.sent_event_id).to eq(event.id)
      expect(elsewhere.reload).not_to be_sent
    end

    it "goes back to unsent when its text changes" do
      described_class.mark_sent!(ticket: note.ticket, event:)
      note.reload

      note.update!(body: "Another remark.")

      expect(note.reload).not_to be_sent
      expect(note.sent_event_id).to be_nil
    end

    it "stays sent when the text is saved unchanged" do
      described_class.mark_sent!(ticket: note.ticket, event:)
      note.reload

      note.update!(body: note.body)

      expect(note.reload).to be_sent
    end
  end

  it "says when it was written on code other than the one shown" do
    expect(note.outdated?("e" * 40)).to be(true)
    expect(note.outdated?("d" * 40)).to be(false)
    expect(note.outdated?(nil)).to be(false)
  end
end
