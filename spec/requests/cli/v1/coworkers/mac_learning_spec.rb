# frozen_string_literal: true

require "rails_helper"

RSpec.describe "Colleagues learn from the tasks they deliver", type: :request do
  include_context "with a goal on a paired Mac"

  let(:password) { SecureRandom.hex(16) + "Aa1!" }
  let(:account) do
    create(:account, password:, password_confirmation: password).tap { |person| create(:membership, organization:, account: person, role: :owner) }
  end
  let(:lesson) { { own: "The form lives in contact.rb", title: "Forms", rule: "Test every form with an empty field" } }

  def take = request_mac(:take, { attempt_id: SecureRandom.uuid })["task"]

  def deliver(learned, taken: take, outcome: "delivered", status: :ok)
    proof = { base: "a" * 64, test: "b" * 64, examples: 3, failures: 0,
              files: [ { path: "app/contact/form.rb", digest: "c" * 64, lines: 10 }, { path: "test/form_test.rb", digest: "d" * 64, lines: 5 } ] }
    request_mac(:report, { attempt_id: taken.fetch("attempt_id"), outcome:, note: "Done", evidence: (proof if outcome == "delivered"), learned: }, status:)
  end

  def start(*titles, role: "Teo")
    approve(*titles, chain: false)
    answer(*tasks.select { |task| titles.include?(task.title) }.map { |task| assign(task, role) })
  end

  def knowledge(**params)
    allow_n_plus_one { get member_coworker_knowledge_path(team_id: team.id, view: "own", **params) }
    Nokogiri::HTML(response.body)
  end

  it "keeps a note for who did the work and gives it back with the next task" do
    start("Form", "Mail")
    expect(take_first = take).to include("memory" => [], "rules" => [])
    deliver(lesson, taken: take_first)
    expect(take).to include("title" => "Mail", "memory" => [ "The form lives in contact.rb" ])
    expect(Coworkers::MemoryNote.sole).to have_attributes(status: "active", puck_id: teo.id, task_attempt_id: take_first["attempt_id"])
  end

  it "never shows the note to another colleague, not even the lead" do
    start("Form")
    start("Mail", role: "Ada")
    deliver(lesson)
    expect(take).to include("title" => "Mail", "memory" => [])
    expect(lead.reload.learned_memory([ project.id ])).to be_empty
  end

  it "lets the lead approve the rule, and the whole squad follows it from the next task" do
    start("Form", "Mail")
    deliver(lesson)
    entry = Coworkers::KnowledgeEntry.sole
    expect(entry).to have_attributes(status: "pending", author_puck_id: teo.id, author_name: "Teo", external: false, source: a_string_including("CLUB-", "Form"))
    expect(take["rules"]).to be_empty
    review = nil
    3.times { review ||= turn.then { |taken| taken&.fetch("role") == "reviewer" ? taken : (answer(taken:) if taken) && nil } }
    answer({ action: "approve_memory", reason: "Useful for every form" }, taken: review)
    expect(entry.reload).to have_attributes(status: "active", reviewer_puck_id: lead.id)
    attempt = Coworkers::TaskAttempt.working.sole
    expect(request_mac(:take, { attempt_id: attempt.id })["task"]["rules"]).to eq([ { "title" => "Forms", "body" => "Test every form with an empty field" } ])
  end

  it "drops what was learned on a project the team lost and keeps the rest" do
    other = create(:project, organization:, key: "SHOP")
    manage(:link, team_id: team.id, project_id: other.id)
    link = Connections::CoworkerProject.find_by!(team_id: team.id, project_id: other.id)
    Connections::PuckProject.find_or_create_by!(puck_id: teo.id, team_project_id: link.id)
    teo.memory_notes.create!(body: "From the club", status: "active", scope: { "project_ids" => [ project.id ] })
    teo.memory_notes.create!(body: "From the shop", status: "active", scope: { "project_ids" => [ other.id ] })
    expect(teo.reload.learned_memory(teo.projects.ids)).to contain_exactly("From the club", "From the shop")
    manage(:unlink, team_id: team.id, project_id: other.id)
    expect(teo.reload.learned_memory(teo.projects.ids)).to eq([ "From the club" ])
  end

  it "saves the delivery even when the lesson cannot be kept" do
    start("Form", "Mail", "Map", "List")
    deliver({ own: "x" * 501, title: "Bad\u202Etitle", rule: "Rule" })
    deliver("nonsense")
    deliver({ own: 5, title: 7, rule: [ "x" ] })
    deliver(lesson.merge(title: "", rule: ""), outcome: "blocked")
    expect(tasks.map(&:status)).to eq(%w[delivered delivered delivered blocked])
    expect(Coworkers::MemoryNote.count + Coworkers::KnowledgeEntry.count).to eq(0)
  end

  it "learns once from a repeated delivery" do
    start("Form")
    taken = take
    2.times { deliver(lesson, taken:) }
    expect([ Coworkers::MemoryNote.count, Coworkers::KnowledgeEntry.count ]).to eq([ 1, 1 ])
  end

  it "lets the person read each note, remove it, and never learns it again" do
    start("Form", "Mail")
    deliver(lesson)
    post login_path, params: { email: account.email, password: }
    row = knowledge.at_css("[data-test=knowledge-note]")
    expect(response.body).to include("Learned at work", "Learned on CLUB")
    expect(row.text).to include("The form lives in contact.rb", "Teo", "Form")
    note = Coworkers::MemoryNote.sole
    post forget_member_coworker_knowledge_path, params: { team_id: team.id, id: note.id }
    expect(response).to redirect_to(member_coworker_knowledge_path(team_id: team.id, view: "own"))
    expect(knowledge.css("[data-test=knowledge-note]")).to be_empty
    expect(knowledge(project_id: project.id).css("[data-test=knowledge-note]")).to be_empty
    second = take
    expect(second["memory"]).to be_empty
    deliver(lesson.merge(title: "", rule: ""), taken: second)
    expect(note.reload.status).to eq("dismissed")
    expect(Coworkers::MemoryNote.count).to eq(1)
  end

  it "keeps the notes of another team out of reach" do
    start("Form")
    deliver(lesson)
    other = manage(:create, name: "LegalBloom")
    post login_path, params: { email: account.email, password: }
    post forget_member_coworker_knowledge_path, params: { team_id: other.id, id: Coworkers::MemoryNote.sole.id }
    expect(response).to have_http_status(:not_found)
    expect(knowledge(team_id: other.id).css("[data-test=knowledge-note]")).to be_empty
    expect(Coworkers::MemoryNote.sole.status).to eq("active")
  end
end
