# frozen_string_literal: true

require "rails_helper"

RSpec.describe "Goals divided into team tasks" do
  let(:organization) { create(:organization) }
  let(:owner) { create(:membership, organization:, role: :owner).account }
  let(:project) { create(:project, organization:, key: "CLUB") }
  let(:team) { manage(:create, name: "Clubbel") }
  let(:message) do
    room = { account: owner, organization:, channel: "director" }
    token = Coworkers::Rooms::History.call(**room).value.token
    Coworkers::Rooms::Post.call(**room, body: "Improve the contact page", token:).value
  end

  around do |example|
    previous = ENV["COWORKERS_ENABLED"]
    ENV["COWORKERS_ENABLED"] = "true"
    example.run
  ensure
    ENV["COWORKERS_ENABLED"] = previous
  end

  before do
    create(:ticket_status, organization:, category: :open) if organization.ticket_statuses.none?
    create(:ticket_priority, organization:) if organization.ticket_priorities.none?
    manage(:link, team_id: team.id, project_id: project.id)
  end

  def manage(action, **options)
    result = Coworkers::Teams::Manage.call(account: owner, organization:, action:, **options)
    raise result.error if result.err?

    result.value
  end

  def task(title, after: [], **fields)
    { "title" => title, "outcome" => "#{title} works", "team" => "Clubbel", "project" => "CLUB", "folder" => "app/contact", "after" => after,
      **fields.stringify_keys }
  end

  def plan(*tasks, **fields)
    command = { "action" => "plan_goal", "reason" => "Asked in chat", "title" => "Better contact page", "outcome" => "People can write to us",
                "tasks" => tasks, **fields.stringify_keys }
    Coworkers::Teams::Direct.call(message:, commands: [ command ]).value.sole
  end

  def decide(change, approve: true, account: owner)
    Coworkers::Goals::Decide.call(account:, organization:, goal_id: change.goal_id, approve:)
  end

  it "starts nothing until the person approves, then opens every task as an ordered ticket" do
    change = plan(task("Form"), task("Message", after: [ "Form" ]))
    expect(change).to have_attributes(status: "applied", action: "plan_goal")
    expect(Ticketing::Ticket.count).to eq(0)
    goal = decide(change).value
    form, message = goal.tasks.reload.to_a
    expect([ form, message ].map(&:status)).to eq(%w[open open])
    expect(form.ticket.description).to include("Form works", "Better contact page")
    expect(message.ticket.blockers).to eq([ form.ticket ])
    expect(message.blockers).to eq([ form ])
    expect(decide(change).value).to eq(goal)
    expect(Ticketing::Ticket.count).to eq(2)
    expect(decide(change, approve: false)).to be_err
  end

  it "keeps the tasks away from the automation" do
    decide(plan(task("Form")))
    ticket = Coworkers::Task.sole.ticket
    expect(Coworkers::Assignments::Route::QUEUED).not_to include(ticket.execution_destination)
    expect(ticket).to have_attributes(execution_destination: "puckies", execution_proposal_id: Coworkers::Goal.sole.id)
  end

  it "opens nothing when the person declines" do
    change = plan(task("Form"))
    expect(decide(change, approve: false)).to be_ok
    expect(Coworkers::Task.sole.status).to eq("cancelled")
    expect(decide(change)).to be_err
    expect(Ticketing::Ticket.count).to eq(0)
  end

  it "refuses work on a project the team does not have" do
    create(:project, organization:, key: "OTHR")
    expect(plan(task("Form", project: "OTHR"))).to have_attributes(status: "refused", refusal: "project_unavailable", goal_id: nil)
    expect(Coworkers::Goal.count).to eq(0)
  end

  it "refuses an incomplete plan" do
    message
    [ [], [ "Form" ], [ task("Form").except("folder") ], [ task("Form", folder: "../secrets") ], [ task("Form", folder: "/etc") ],
      [ task("Form"), task("Form") ], [ task("Form", after: [ "Later" ]), task("Later") ], [ task("Form", title: " ") ],
      Array.new(21) { |index| task("Task #{index}") } ].each do |tasks|
      result = Coworkers::Goals::Propose.call(account: owner, organization:, message:, title: "Goal", outcome: "Done", tasks:)
      expect(result).to be_err
    end
    expect(Coworkers::Goal.count).to eq(0)
  end

  it "stops the approval when the project was taken from the team meanwhile" do
    change = plan(task("Form"))
    manage(:unlink, team_id: team.id, project_id: project.id)
    expect(decide(change)).to be_err
    expect(Coworkers::Goal.sole.status).to eq("proposed")
    expect(Ticketing::Ticket.count).to eq(0)
  end

  it "lets only the person who asked decide" do
    change = plan(task("Form"))
    expect(decide(change, account: create(:membership, organization:, role: :admin).account)).to be_err
    expect(Coworkers::Goal.sole.status).to eq("proposed")
  end

  it "lets a team lead propose work outside the goal, never start it" do
    lead = manage(:add_role, team_id: team.id, name: "Ada", instructions: "Lead", project_ids: [ project.id ])
    room = { account: owner, organization:, channel: "team-#{team.id}" }
    note = Coworkers::Rooms::Post.call(**room, body: "Plan it", token: Coworkers::Rooms::History.call(**room).value.token).value
    command = { "action" => "plan_goal", "reason" => "x", "title" => "x", "outcome" => "x", "tasks" => [ task("Form") ] }
    expect(Coworkers::Teams::Direct.call(message: note, commands: [ command ], actor: lead).value.sole.status).to eq("applied")
    expect(Coworkers::Goal.sole.status).to eq("proposed")
    expect(Ticketing::Ticket.count).to eq(0)
  end
end
