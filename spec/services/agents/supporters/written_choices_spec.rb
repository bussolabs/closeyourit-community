# frozen_string_literal: true

require "rails_helper"

# CYRA-1470 — what is already written about a project, for whoever answers a machine's questions.
RSpec.describe Agents::Supporters::WrittenChoices do
  let(:organization) { create(:organization) }
  let(:project) { create(:project, organization:) }
  let(:other_project) { create(:project, organization:) }
  let(:ticket) { create(:ticket, organization:, project:) }
  let(:questions) { [ build(:ticket_question, ticket:, organization:, body: "Which months count?") ] }

  before { allow(Embeddings::QueryVector).to receive(:call).and_return(Result.ok(basis_vector(0))) }
  before { allow(Embeddings::Rerank).to receive(:call).and_return(Result.err(AppError.new("off", code: "R502-AI-002"))) }

  def page(**attributes)
    create(:knowledge_page, embedding: basis_vector(0),
                            embedding_version: Ai::Configuration.current.embedding_version, **attributes)
  end

  def answered(on: ticket_of(project), origin: :human, body: "Which year?", reply: "The current one")
    question = create(:ticket_question, ticket: on, organization:, body:)
    answer = create(:ticket_answer, question:, organization:, body: reply, origin:)
    question.update!(answered_at: Time.current, resolved_answer: answer)
  end

  def ticket_of(owner) = create(:ticket, organization:, project: owner)

  def written = described_class.call(ticket:, questions:)

  it "carries the published pages of the project that fit the questions" do
    page(project:, title: "Months", body: "Count the finished months only.")

    expect(written[:pages]).to eq([ { title: "Months", body: "Count the finished months only." } ])
  end

  it "leaves out proposals and the pages of another project" do
    page(project:, status: :in_review)
    page(project: other_project)

    expect(written[:pages]).to be_empty
  end

  it "cuts a long page and limits how many it carries" do
    Array.new(described_class::MAX_PAGES + 1) { page(project:, body: "a" * (described_class::PAGE_CHARS + 50)) }

    expect(written[:pages].size).to eq(described_class::MAX_PAGES)
    expect(written[:pages].first[:body].length).to eq(described_class::PAGE_CHARS)
  end

  it "carries the questions a person already answered on the project" do
    earlier = ticket_of(project)
    answered(on: earlier)

    expect(written[:past_answers]).to eq([ { ticket: earlier.code, question: "Which year?", answer: "The current one" } ])
  end

  it "leaves out answers given by an agent and those of another project" do
    answered(origin: :agent)
    answered(on: ticket_of(other_project))

    expect(written[:past_answers]).to be_empty
  end

  it "keeps the newest answers within the limit" do
    stub_const("#{described_class}::MAX_ANSWERS", 1)
    travel_to(2.days.ago) { answered(reply: "Old") }
    answered(reply: "New")

    expect(written[:past_answers].map { |row| row[:answer] }).to eq([ "New" ])
  end

  it "still carries the past answers when the search service is down" do
    allow(Embeddings::QueryVector).to receive(:call).and_return(Result.err(AppError.new("down", code: "R502-AI-002")))
    answered

    expect(written).to include(pages: [], past_answers: [ hash_including(answer: "The current one") ])
  end
end
