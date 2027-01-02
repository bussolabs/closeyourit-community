# frozen_string_literal: true

require "rails_helper"

RSpec.describe "The director tells what nobody asked in a chat", type: :request do
  include_context "with a goal on a paired Mac"

  def room(**fields) = request_mac(:room, { channel: "director", **fields })
  def unasked(**fields) = room(**fields)["messages"].select { |message| message["unasked"] }
  def words(key, **values) = I18n.t("member.coworker_goals.unasked.#{key}", locale: account.effective_locale, **values)

  def propose(title = "Hours", **fields)
    plan = [ { "title" => "Page", "outcome" => "It opens", "team" => "Clubbel", "project" => "CLUB", "folder" => "app", "after" => [] } ]
    Coworkers::Goals::Propose.call(account:, organization:, title:, outcome: "People read them", tasks: plan, **fields).value
  end

  def say(body, at: Time.current)
    request_mac(:say, { body:, token: room["token"] }).fetch("id").tap { |id| Chat::Message.where(id:).update_all(created_at: at) }
  end

  it "shows the plan of a lead with its name, and then what became of it" do
    goal = propose(lead:)
    expect(unasked.sole).to include("reply" => words(:proposed), "by" => "Ada", "body" => "", "waiting" => nil,
                                    "goals" => [ include("id" => goal.id, "title" => "Hours", "status" => "proposed") ])
    expect(request_mac(:room, { channel: "team-#{team.id}" })["messages"]).to be_empty
    request_mac(:decide, { goal_id: goal.id, decision: "decline" })
    expect(unasked.sole["goals"].sole["status"]).to eq("declined")
  end

  it "says once that the work ended, with what was done and what was dropped" do
    goal = approve("Form", "Page", chain: false)
    expect(unasked.pluck("id")).to eq([ "proposed-#{goal.id}" ])
    form, page = tasks
    form.update!(status: "done")
    page.update!(status: "cancelled")
    2.times { allow_n_plus_one { Coworkers::Goals::Rounds.call(goal: goal.reload) } }
    expect(unasked.last).to include("id" => "ended-#{goal.id}", "goals" => [],
                                    "reply" => [ words(:completed, title: "Contacts"), "- Form", words(:dropped), "- Page" ].join("\n"))
    expect(unasked.size).to eq(2)
  end

  it "names a part that was dropped while the rest of its task was done" do
    goal = approve("Form")
    parts = [ "Text", "Color" ].map { |title| { title:, outcome: "It works", role: "Teo", folder: "app/contact", after: [] } }
    answer({ action: "divide_task", task: code(tasks.sole), reason: "Two skills", tasks: parts })
    tasks.last(2).zip(%w[done cancelled]) { |part, status| part.update!(status:) }
    allow_n_plus_one { allow_lazy_loading { Coworkers::Goals::Rounds.call(goal: goal.reload) } } # Each ticket closes on its own.
    expect(unasked.last["reply"]).to eq([ words(:completed, title: "Contacts"), "- Form", words(:dropped), "- Color" ].join("\n"))
  end

  it "says that the work stopped when nothing was done" do
    goal = approve("Form")
    tasks.sole.update!(status: "cancelled")
    allow_n_plus_one { Coworkers::Goals::Rounds.call(goal: goal.reload) }
    expect(unasked.last["reply"]).to eq([ words(:stopped, title: "Contacts"), words(:dropped), "- Form" ].join("\n"))
  end

  it "keeps the order of the chat, and every page has only its own time" do
    stub_const("Coworkers::Rooms::History::PAGE", 1)
    first = say("First", at: 3.hours.ago)
    early = propose("Early", lead:).tap { |goal| goal.update_columns(created_at: 2.hours.ago) }
    second = say("Second", at: 1.hour.ago)
    late = propose("Late", lead:)
    expect(room["messages"].pluck("id")).to eq([ second, "proposed-#{late.id}" ])
    expect(room(before: room["before"])["messages"].pluck("id")).to eq([ first, "proposed-#{early.id}" ])
  end

  it "never tells one person about the goals of another" do
    other = create(:membership, organization:, role: :admin).account
    Coworkers::Goal.create!(organization:, account: other, title: "Private", outcome: "Nobody else reads it")
    expect(unasked).to be_empty
  end
end
