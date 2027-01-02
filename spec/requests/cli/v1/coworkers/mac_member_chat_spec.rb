# frozen_string_literal: true

require "rails_helper"

RSpec.describe "A single colleague answers in the chat", type: :request do
  include_context "with a goal on a paired Mac"

  def room(channel) = request_mac(:room, { channel: })

  def say(channel, body, **fields)
    request_mac(:say, { channel:, body:, token: room(channel)["token"], **fields })
  end

  def reply(taken, text, *commands, status: :ok)
    request_mac(:answer, { turn_id: taken["id"], attempt_id: taken["attempt_id"], reply: text, commands: }, status:)
  end

  # The work of the goal called the lead before the person wrote.
  def after_the_lead
    answer(taken: turn)
    turn
  end

  def pass(reason = "The owner wants a page with the opening hours") = { action: "pass_to_lead", reason: }

  let(:private_room) { "puck-#{teo.id}" }
  let(:team_room) { "team-#{team.id}" }

  it "answers in private with what it is doing and why it stopped" do
    approve("Form")
    task = tasks.sole
    attempt = task.attempts.create!(id: SecureRandom.uuid, puck_id: teo.id, device_id: device.id, expires_at: 1.minute.from_now)
    attempt.update!(status: "blocked", note: "Which address?", finished_at: Time.current)
    task.update!(status: "blocked", puck_id: teo.id, waits_for: "owner")
    Coworkers::Turn.delete_all
    expect(room(private_room)["answers"]).to be(true)
    say(private_room, "How is it going?")
    expect(room(private_room)["messages"].sole).to include("waiting" => I18n.t("member.coworker_chat.director_turn.waiting", name: "Teo", locale: account.effective_locale))
    taken = turn
    expect(taken).to include("role" => "member", "name" => "Teo", "team" => "Clubbel", "lead" => "Ada", "instructions" => "Write code",
                             "projects" => [ "CLUB" ], "message" => "How is it going?", "finished" => [])
    expect(taken["tasks"].sole).to include("title" => "Form", "status" => "blocked", "waits_for" => "owner",
                                           "history" => include(include("note" => "Which address?")))
    reply(taken, "I need the address.")
    expect(room(private_room)["messages"].sole).to include("reply" => "I need the address.", "by" => "Teo", "waiting" => nil, "passed" => nil)
    expect(room(team_room)["messages"]).to be_empty
  end

  it "knows only its own tasks, also the finished ones" do
    approve("Form", "Page", chain: false)
    mine, other = tasks
    mine.update!(puck_id: teo.id, status: "done")
    other.update!(puck_id: lead.id)
    say(private_room, "What did you do?")
    expect(after_the_lead).to include("role" => "member", "tasks" => [], "finished" => [ "Form" ])
  end

  it "passes new work once to its lead, who answers in the same chat" do
    say(private_room, "Make a page with the opening hours")
    asked = turn
    expect(reply(asked, "I told Ada.", pass, pass)["changes"]).to eq([ { "action" => "pass_to_lead", "status" => "applied", "refusal" => nil },
                                                                       { "action" => "pass_to_lead", "status" => "refused", "refusal" => "already_passed" } ])
    shown = room(private_room)["messages"].sole
    expect(shown).to include("reply" => "I told Ada.", "by" => "Teo")
    expect(shown["changes"].first).to include("Ada")
    expect(shown["passed"]).to include("by" => "Ada", "reply" => nil, "waiting" => be_present)

    taken = turn
    expect(taken).to include("role" => "lead", "name" => "Ada", "message" => "Make a page with the opening hours",
                             "passed_by" => { "name" => "Teo", "request" => "The owner wants a page with the opening hours" },
                             "history" => [ { "message" => "Make a page with the opening hours", "reply" => "I told Ada.", "by" => "Teo" } ])
    plan = { action: "plan_goal", reason: "Asked", title: "Hours", outcome: "People read the hours",
             tasks: [ { title: "Page", outcome: "It opens", team: "Clubbel", project: "CLUB", folder: "app", after: [] } ] }
    first = reply(taken, "Here is the plan.", plan)
    expect(first["changes"].sole).to include("action" => "plan_goal", "status" => "applied")
    expect(reply(taken, "Here is the plan.", plan)).to eq(first)
    expect(Coworkers::Goal.sole.status).to eq("proposed")
    shown = room(private_room)["messages"].sole["passed"]
    expect(shown).to include("reply" => "Here is the plan.", "waiting" => nil)
    expect(shown["goals"].sole).to include("id" => Coworkers::Goal.sole.id, "title" => "Hours", "status" => "proposed", "teams" => [ "Clubbel" ],
                                           "tasks" => [ include("title" => "Page") ])
    expect(room(team_room)["messages"]).to be_empty
    expect(turn).to be_nil
    request_mac(:decide, { goal_id: shown["goals"].sole["id"], decision: "approve" })
    expect(room(private_room)["messages"].sole["passed"]["goals"].sole)
      .to include("status" => "approved", "label" => I18n.t("member.coworker_goals.states.approved", locale: account.effective_locale))
  end

  it "answers in the team when it is named, and keeps what was said in private out of it" do
    say(private_room, "A secret")
    reply(turn, "I keep it.")
    shown = room(team_room)
    expect(shown["mentions"].pluck("name")).to contain_exactly("Ada", "Teo")
    say(team_room, "Teo, are you free?", mention: shown["mentions"].find { |row| row["name"] == "Teo" }["token"])
    taken = turn
    expect(taken).to include("role" => "member", "name" => "Teo", "history" => [])
    reply(taken, "Yes.")
    expect(room(team_room)["messages"].sole).to include("reply" => "Yes.", "by" => "Teo")
    say(team_room, "And you, Ada?")
    expect(turn).to include("role" => "lead", "name" => "Ada", "history" => [ { "message" => "Teo, are you free?", "reply" => "Yes.", "by" => "Teo" } ])
  end

  it "lets the lead lead also in private" do
    say("puck-#{lead.id}", "We need a tester")
    taken = turn
    expect(taken).to include("role" => "lead", "name" => "Ada", "project_ids" => { "CLUB" => project.id })
    role = { action: "add_role", name: "Eva", reason: "Nobody tests", instructions: "Test", projects: [ "CLUB" ] }
    expect(reply(taken, "Eva will test.", role)["changes"].sole["status"]).to eq("applied")
  end

  it "gives a colleague no power of a lead, and says when there is no lead to pass to" do
    say(private_room, "Hire somebody")
    role = { action: "add_role", name: "Eva", reason: "Asked", instructions: "Test", projects: [ "CLUB" ] }
    expect(reply(turn, "Done.", role)["changes"].sole).to include("status" => "refused", "refusal" => "not_allowed")
    manage(:add_role, team_id: team.id, name: "Second", instructions: "Lead", project_ids: [ project.id ])
    say(private_room, "Make a page")
    expect(reply(turn, "I would tell my lead.", pass)["changes"].sole).to include("status" => "refused", "refusal" => "no_lead")
    expect(Coworkers::Turn.waiting).to be_empty
  end

  it "asks nobody when the message has no words of the owner or the colleague was suspended" do
    say(private_room, "> a quote")
    expect(Coworkers::Turn.count).to eq(0)
    say(private_room, "Hello")
    teo.reload.update!(role_enabled: false)
    expect(turn).to be_nil
    expect(Coworkers::Turn.sole.status).to eq("failed")
  end
end
