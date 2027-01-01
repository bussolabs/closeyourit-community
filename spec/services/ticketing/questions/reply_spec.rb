require "rails_helper"

# CYRA-1002 — the Questions tab and the CLI answer one question, the one they name.
RSpec.describe Ticketing::Questions::Reply, type: :service do
  let(:organization) { create(:organization) }
  let(:project) { create(:project, organization:) }
  let(:ticket) { create(:ticket, organization:, project:) }
  let(:author) do
    create(:account).tap { |a| create(:membership, account: a, organization:, role: :member) }
  end

  it "answers the question of a person" do
    question = create(:ticket_question, ticket:, author:)

    result = described_class.call(question:, author:, body: "Done.")

    expect(result).to be_ok
    expect(result.value).to have_attributes(body: "Done.", author:, choice_index: nil)
    expect(question.reload).to have_attributes(answered_at: be_present, resolved_answer: result.value)
  end

  it "refuses a withdrawn question" do
    question = create(:ticket_question, ticket:, author:, closed_at: Time.current)

    result = described_class.call(question:, author:, body: "Too late.")

    expect(result).not_to be_ok
    expect(result.error.code).to eq("R409-QUESTION-001")
    expect(question.answers).to be_empty
  end

  it "records the answer on a concluded ticket" do
    question = create(:ticket_question, ticket:, author:)
    ticket.update_columns(status_id: create(:ticket_status, organization:, category: :done).id)

    expect(described_class.call(question:, author:, body: "That one.")).to be_ok
    expect(question.reload.answered_at).to be_present
  end

  # CYRA-1512 — the machines are off for good: the questions of an old run are answered like any other, and the run
  # stays as it was left.
  describe "with the questions of an old run" do
    let!(:run) { leave_old_run(ticket, triage_started_at: 1.day.ago) }
    let!(:first) { create(:ticket_question, :from_agent, :blocking, ticket:, organization:, body: "First?", position: 1) }
    let!(:second) { create(:ticket_question, :from_agent, :blocking, ticket:, organization:, body: "Second?", position: 2) }

    it "answers only the named one and wakes nothing" do
      expect do
        expect(described_class.call(question: second, author:, body: "Only the second.")).to be_ok
      end.not_to change { old_run(run) }

      expect(second.reload.resolved_answer).to have_attributes(body: "Only the second.", covers_round: false)
      expect(ticket.questions.open.pluck(:body)).to eq([ "First?" ])
    end

    it "answers the others one at a time, each with its own words, and the block lifts with the last one" do
      described_class.call(question: second, author:, body: "Two.")
      expect(ticket.questions.blocking_open).to eq([ first ])
      described_class.call(question: first, author:, body: "One.")

      expect(ticket.questions.blocking_open).to be_empty
      expect([ first, second ].map { |question| question.reload.resolved_answer.body }).to eq([ "One.", "Two." ])
    end
  end

  # CYRA-1033 — a click on a proposed answer: the answer reads as the label and remembers which one.
  describe "with a choice" do
    let(:question) do
      create(:ticket_question, :from_agent, ticket:, organization:, body: "Email or show?",
                                            options: [ { "label" => "Show only", "recommended" => true }, { "label" => "Email" } ])
    end

    it "answers with the chosen label and records the choice" do
      result = described_class.call(question:, author:, body: nil, choice: 2)

      expect(result).to be_ok
      expect(question.reload.answered_at).to be_present
      expect(question.resolved_answer).to have_attributes(body: "Email", choice_index: 2)
    end

    it "records one choice after the question author leaves" do
      original = question.slice(:author_id, :ticket_id, :body, :options)
      Connections::Membership.find_by!(organization:, account: question.author).destroy!

      result = described_class.call(question:, author:, body: nil, choice: 2)

      expect(result).to be_ok
      expect(question.reload).to have_attributes(original.symbolize_keys)
      expect(question.answered_at).to be_present
      expect(question.answers).to contain_exactly(result.value)
      expect(question.resolved_answer).to have_attributes(author:, body: "Email", choice_index: 2)
      expect(ticket.events.where(action: "question_answered").count).to eq(1)
    end

    it "refuses a choice out of range and leaves the question open" do
      result = described_class.call(question:, author:, body: nil, choice: 3)

      expect(result).not_to be_ok
      expect(result.error.code).to eq("R422-QUESTION-003")
      expect(question.reload).to be_open
    end

    it "refuses a choice together with a typed answer" do
      result = described_class.call(question:, author:, body: "Something else", choice: 1)

      expect(result.error.code).to eq("R422-QUESTION-003")
      expect(question.reload.answers).to be_empty
    end

    it "keeps typed answers without a choice" do
      described_class.call(question:, author:, body: "Show it, and email on Fridays")

      expect(question.reload.resolved_answer.choice_index).to be_nil
    end
  end
end
