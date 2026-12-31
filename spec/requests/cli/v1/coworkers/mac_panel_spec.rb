# frozen_string_literal: true

require "rails_helper"

RSpec.describe "The Mac app reads the state and passes on the owner's decisions", type: :request do
  include_context "with a goal on a paired Mac"

  def panel = request_mac(:overview, {})

  def propose(title = "Form")
    task = { "title" => title, "outcome" => "It works", "team" => "Clubbel", "project" => "CLUB", "folder" => "app/contact", "after" => [] }
    Coworkers::Goals::Propose.call(account:, organization:, title: "Contacts", outcome: "People write to us", tasks: [ task ]).value
  end

  def block(task, status: "blocked", note: "Which address?")
    attempt = task.attempts.create!(id: SecureRandom.uuid, puck_id: teo.id, device_id: device.id, expires_at: 1.minute.from_now)
    attempt.update!(status:, note:, finished_at: Time.current)
    task.update!(status:, puck_id: teo.id, waits_for: "owner")
  end

  it "shows a goal to approve, then its tasks with the words of the web page" do
    goal = propose
    waiting = panel
    expect(waiting["goals"].sole).to include("id" => goal.id, "title" => "Contacts", "teams" => [ "Clubbel" ], "tasks" => [ include("title" => "Form", "where" => a_string_including("CLUB")) ])
    expect(request_mac(:decide, { goal_id: goal.id, decision: "approve" })).to eq("status" => "approved")
    after = panel
    expect(after["goals"]).to be_empty
    expect(after["tasks"].sole).to include("title" => "Form", "state" => "waiting", "ticket" => code(tasks.sole),
                                           "reason" => I18n.t("member.coworker_overview.reasons.nobody", locale: account.effective_locale))
    expect(after["counts"]).to include("waiting" => 1)
  end

  it "never starts work from a confirmation the web already overtook" do
    goal = propose
    Coworkers::Goals::Decide.call(account:, organization:, goal_id: goal.id, approve: false)
    request_mac(:decide, { goal_id: goal.id, decision: "approve" }, status: :conflict)
    expect(panel).to include("goals" => [], "tasks" => [])
    expect(Ticketing::Ticket.count).to eq(0)
  end

  it "approves once when the same confirmation arrives twice" do
    goal = propose
    2.times { request_mac(:decide, { goal_id: goal.id, decision: "approve" }) }
    expect(Ticketing::Ticket.count).to eq(1)
  end

  it "asks only what waits for the owner and sends the answer back to the team" do
    approve("Form")
    task = tasks.sole
    expect(panel["questions"]).to be_empty
    block(task)
    expect(panel["questions"].sole).to include("id" => task.id, "outcome" => "Form works", "status" => "blocked", "note" => "Which address?")
    request_mac(:settle, { task_id: task.id, decision: "resume", note: "" }, status: :conflict)
    expect(request_mac(:settle, { task_id: task.id, decision: "resume", note: "Use the office one" })).to eq("status" => "open")
    expect(panel["questions"]).to be_empty
    expect(task.reload.history.last).to include(note: "Use the office one")
  end

  it "shows the face of who works on a task, when somebody took it" do
    approve("Form")
    expect(panel["tasks"].sole).to include("look" => nil)
    block(tasks.sole)
    expect(panel["tasks"].sole).to include("look" => Coworkers::Office::Crew.look(teo.id))
  end

  it "translates a stop decided by the Mac itself" do
    approve("Form")
    block(tasks.sole, note: "mac:tests_red")
    expect(panel["questions"].sole["note"]).to eq(I18n.t("member.coworker_goals.mac.tests_red", locale: account.effective_locale))
  end

  it "writes to the director once and shows the reply" do
    body = { body: "Open a team for the site", token: panel["token"] }
    first = request_mac(:say, body)
    expect(request_mac(:say, body)).to eq(first)
    expect(panel["messages"].sole).to include("body" => "Open a team for the site", "reply" => nil, "waiting" => be_present)
    command = { action: "open_team", name: "Web", reason: "Site", lead: { name: "Eva", instructions: "Lead" } }
    answer(command, taken: turn)
    expect(panel["messages"].sole).to include("reply" => "Done.", "waiting" => nil, "changes" => [ a_string_including("Web") ])
  end

  describe "files" do
    let(:png) { "iVBORw0KGgoAAAANSUhEUgAAAAEAAAABCAYAAAAfFcSJAAAADUlEQVR42mNk+M9QDwADhgGAWjR9awAAAABJRU5ErkJggg==" }

    def say(files, **options)
      request_mac(:say, { body: "Read these", token: panel["token"], input_files: files }, **options)
    end

    it "keeps the files of a message and hands them to the director, videos by name only" do
      notes = [ "Open at nine" ].pack("m0")
      say([ { name: "notes.txt", data: notes }, { name: "shop.png", data: png } ])
      expect(panel["messages"].sole["files"]).to eq(%w[notes.txt shop.png])
      message = Chat::Message.find(panel["messages"].sole["id"])
      message.room_files.create!(filename: "tour.mp4", content_type: "video/mp4", position: 2, byte_size: 1, digest: "x", payload: "x")
      taken = turn
      expect(taken["files"]).to eq([ { "name" => "notes.txt", "type" => "text/plain", "data" => notes }, { "name" => "shop.png", "type" => "image/png", "data" => png },
                                     { "name" => "tour.mp4", "type" => "video/mp4", "data" => nil } ])
      answer(taken:)
      request_mac(:say, { body: "And now?", token: panel["token"] })
      later = turn
      expect(later).not_to have_key("files")
      expect(later["history"].sole["files"]).to eq(%w[notes.txt shop.png tour.mp4])
    end

    it "posts once when the same message with files arrives twice" do
      body = { body: "Read these", token: panel["token"], input_files: [ { name: "notes.txt", data: [ "x" ].pack("m0") } ] }
      expect(request_mac(:say, body)).to eq(request_mac(:say, body))
      expect(Coworkers::RoomFile.count).to eq(1)
    end

    it "refuses a file that is not what it says, and never logs its content" do
      say([ { name: "shop.png", data: [ "not an image" ].pack("m0") } ], status: :unprocessable_content)
      say([ { name: "notes.txt", data: "***" } ], status: :unprocessable_content)
      say([ { name: "notes.txt" } ], status: :unprocessable_content)
      say("notes.txt", status: :unprocessable_content)
      expect(Chat::Message.count).to eq(0)
      filter = ActiveSupport::ParameterFilter.new(Rails.application.config.filter_parameters)
      expect(filter.filter("input_files" => [ { "data" => "abc" } ]).to_s).not_to include("abc")
    end
  end

  it "refuses unknown fields, wrong decisions and a disconnected Mac" do
    request_mac(:overview, { extra: "1" }, status: :unprocessable_content)
    request_mac(:decide, { goal_id: propose.id, decision: "delete" }, status: :unprocessable_content)
    request_mac(:say, { body: [ "x" ], token: "y" }, status: :unprocessable_content)
    request_mac(:decide, { goal_id: SecureRandom.uuid, decision: "approve" }, status: :not_found)
    Coworkers::MacPairing.new(account:, organization:, token: secret).disconnect(device.id)
    request_mac(:overview, {}, status: :not_found)
  end

  it "keeps another person's goals out" do
    other = create(:account)
    Coworkers::Goal.create!(organization:, account: other, title: "Secret", outcome: "x", status: "proposed")
    expect(panel.to_json).not_to include("Secret")
  end

  it "says what changed, what was refused and what the person took back" do
    said = ->(key, **values) { I18n.t("member.coworker_chat.director_turn.#{key}", locale: account.effective_locale, **values) }
    request_mac(:say, { body: "Organize the site", token: panel["token"] })
    open_team = ->(name) { { action: "open_team", name:, reason: "Site", lead: { name: "Eva", instructions: "Lead" } } }
    answer(open_team.call("Web"), open_team.call("Clubbel"))
    expect(panel["messages"].sole["changes"]).to eq([ said.call("opened", team: "Web"), said.call("refusals.name_taken") ])
    allow_n_plus_one { expect(Coworkers::Teams::Undo.call(account:, organization:, change_id: Coworkers::TeamChange.find_by!(status: "applied").id)).to be_ok }
    expect(panel["messages"].sole["changes"].first).to eq(said.call("removed"))
  end

  it "shows a question that came without words" do
    approve("Form")
    block(tasks.sole, note: nil)
    expect(panel["questions"].sole).to include("note" => nil, "title" => "Form")
  end
end
