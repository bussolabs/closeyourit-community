# frozen_string_literal: true

require "rails_helper"

RSpec.describe "Two teams share one Mac", type: :request do
  include_context "with a goal on a paired Mac"

  let(:other_project) { create(:project, organization:, key: "SITE") }
  let(:other_team) { manage(:create, name: "Website") }
  let!(:marta) do
    manage(:link, team_id: other_team.id, project_id: other_project.id)
    manage(:add_role, team_id: other_team.id, name: "Marta", instructions: "Lead the website", project_ids: [ other_project.id ])
  end
  let(:proof) do
    { base: "a" * 64, test: "b" * 64, examples: 3, failures: 0, files: [ { path: "app/contact/form.rb", digest: "c" * 64, lines: 10 } ] }
  end

  before do
    approve("Form", "Guide", "Page", chain: false)
    approve("Home", "Prices", chain: false, team: "Website", project: "SITE")
    2.times do
      taken = turn
      role = taken["name"] == "Marta" ? "Marta" : "Teo"
      answer(*taken["tasks"].map { |task| { action: "assign_task", task: task["task"], role:, reason: "Right skill" } }, taken:)
    end
  end

  def take = request_mac(:take, { attempt_id: SecureRandom.uuid }).fetch("task")

  def report(taken, outcome)
    request_mac(:report, { attempt_id: taken.fetch("attempt_id"), outcome:, note: "Here is why", evidence: (proof if outcome == "delivered"), learned: nil })
  end

  it "alternates between the teams, whichever goal is older" do
    titles = Array.new(5) { take.tap { |taken| report(taken, "delivered") }.fetch("title") }
    expect(titles).to eq(%w[Form Home Guide Prices Page])
  end

  it "keeps one team moving while the other waits for an answer, with the reason and who must give it" do
    5.times { take.tap { |taken| report(taken, taken["project_id"] == project.id ? "blocked" : "delivered") } }
    expect(tasks.group_by(&:team_id).transform_values { |list| list.map(&:status).uniq }).to eq(team.id => [ "blocked" ], other_team.id => [ "delivered" ])
    stuck = Coworkers::Task.preload(:attempts, events: :puck, attempts: :puck).find_by!(title: "Form")
    expect([ stuck.waits_for, stuck.history.last ]).to match([ "lead", include(kind: "blocked", note: "Here is why") ])
    # Each side hears only about its own goal. Marta did the work herself, so the director judges it.
    calls = Array.new(2) { turn.tap { |taken| answer(taken:) } }
    expect(calls.to_h { |call| [ call["name"] || call["role"], call["tasks"].pluck("title") ] }).to eq("Ada" => %w[Form Guide Page], "director" => %w[Home Prices])
  end

  it "answers a team lead while the other team is working" do
    working = take
    Coworkers::Turn.open_work(Coworkers::Goal.order(:created_at).last, puck_id: marta.id)
    expect(turn).to include("name" => "Marta")
    request_mac(:keep, { attempt_id: working["attempt_id"] })
  end

  it "keeps the files and the tasks of each team apart" do
    taken = [ take, nil ]
    report(taken.first, "delivered")
    taken[1] = take
    expect(taken.pluck("project_id")).to eq([ project.id, other_project.id ])
    refused = Coworkers::Goals::Shape.call(lead: marta, account:, command: { "action" => "cancel_task", "task" => code(tasks.first), "reason" => "No" })
    expect(refused.error.message).to eq("task_unavailable")
  end

  it "keeps five projects apart, two with one team and three with the other" do
    legal, shop, blog = %w[DOCS SHOP BLOG].map { |key| create(:project, organization:, key:) }
    # Each link repeats the permission checks on purpose.
    allow_n_plus_one do
      { legal => team, shop => other_team, blog => other_team }.each { |row, owner| manage(:link, team_id: owner.id, project_id: row.id) }
    end
    expect(Connections::CoworkerProject.where(team_id: team.id).pluck(:project_id)).to contain_exactly(project.id, legal.id)
    expect(Connections::CoworkerProject.where(team_id: other_team.id).pluck(:project_id)).to contain_exactly(other_project.id, shop.id, blog.id)
    allow_n_plus_one do
      marta.team.links.find_each { |link| Connections::PuckProject.find_or_create_by!(puck_id: marta.id, team_project_id: link.id) }
    end
    approve("Cart", chain: false, team: "Website", project: "SHOP")
    taken = turn
    expect(taken).to include("name" => "Marta", "projects" => contain_exactly("SITE", "SHOP", "BLOG"))
    answer({ action: "assign_task", task: code(tasks.find { |task| task.title == "Cart" }), role: "Marta", reason: "Right skill" }, taken:)
    order = Array.new(4) { take.then { |task| report(task, "blocked") && task["project_id"] } }
    expect(order.each_slice(2)).to all(contain_exactly(project.id, satisfy { |id| [ other_project.id, shop.id ].include?(id) }))
  end
end
