# frozen_string_literal: true

require "rails_helper"

RSpec.describe "Director answers in the local chat", type: :request do
  let(:organization) { create(:organization) }
  let(:password) { SecureRandom.hex(16) + "Aa1!" }
  let(:account) { create(:account, password:, password_confirmation: password) }
  let!(:membership) { create(:membership, account:, organization:, role: :owner) }
  let(:pairing) { Coworkers::MacPairing.new(account:, organization:, token: SecureRandom.hex(32)) }
  let(:scope) { "member.coworker_chat.director_turn" }

  around do |example|
    previous = ENV["COWORKERS_ENABLED"]
    ENV["COWORKERS_ENABLED"] = "true"
    example.run
  ensure
    ENV["COWORKERS_ENABLED"] = previous
  end

  before do
    host! "127.0.0.1"
    post login_path, params: { email: account.email, password: }
  end

  def ask(text = "Organize LegalBloom")
    token = Coworkers::Rooms::History.call(account:, organization:, channel: "director").value.token
    Coworkers::Rooms::Post.call(account:, organization:, channel: "director", body: text, token:).value
  end

  def answer(message, reply, *commands)
    Coworkers::Teams::Direct.call(message:, commands:)
    Coworkers::Turn.find_by!(message:).update!(status: "answered", reply:, answered_at: Time.current, attempts: 1,
                                                        attempt_id: SecureRandom.uuid)
  end

  def open_team(name)
    { "action" => "open_team", "name" => name, "reason" => "It needs a squad", "lead" => { "name" => "Ada", "instructions" => "Lead" } }
  end

  def chat
    get member_coworker_chat_path
    expect(response).to have_http_status(:ok)
    Nokogiri::HTML5(response.body).at_css("[data-test='coworkers-chat']")
  end

  it "says where the text goes, with and without a paired Mac" do
    expect(chat.at_css("#room-privacy").text).to include(I18n.t("member.coworker_chat.director_offline"))
    pairing.pair(confirmed: true)
    expect(chat.at_css("#room-privacy").text).to include(I18n.t("member.coworker_chat.director_notice"))
  end

  it "shows a waiting, a failed and an answered message" do
    pairing.pair(confirmed: true)
    message = ask
    expect(chat.at_css("[data-test='director-turn']").text).to include(I18n.t("#{scope}.waiting", name: I18n.t("member.coworker_chat.director")))
    Coworkers::Turn.sole.update!(status: "failed")
    expect(chat.at_css("[data-test='director-turn']").text).to include(I18n.t("#{scope}.failed", name: I18n.t("member.coworker_chat.director")))
    answer(message, "<b>Done</b>", open_team("LegalBloom"), { "action" => "link", "reason" => "Needs CLUB" })
    turn = chat.at_css("[data-test='director-turn']")
    expect(turn.text).to include("<b>Done</b>", "LegalBloom", "It needs a squad", I18n.t("#{scope}.refusals.not_allowed"))
    expect(turn.css("[data-test='director-undo']").size).to eq(1)
  end

  it "shows a goal with its tasks and asks for one decision" do
    pairing.pair(confirmed: true)
    create(:ticket_status, organization:, category: :open) if organization.ticket_statuses.none?
    create(:ticket_priority, organization:) if organization.ticket_priorities.none?
    team = Coworkers::Teams::Manage.call(account:, organization:, action: :create, name: "Clubbel").value
    project = create(:project, organization:, key: "CLUB")
    Coworkers::Teams::Manage.call(account:, organization:, action: :link, team_id: team.id, project_id: project.id)
    tasks = [ [ "Form", [] ], [ "Message", [ "Form" ] ] ].map do |title, after|
      { "title" => title, "outcome" => "#{title} works", "team" => "Clubbel", "project" => "CLUB", "folder" => "app/contact", "after" => after }
    end
    answer(ask, "Here is the plan", { "action" => "plan_goal", "reason" => "Asked", "title" => "<i>Contacts</i>", "outcome" => "People write", "tasks" => tasks })
    card = chat.at_css("[data-test='coworker-goal']")
    expect(card.text).to include("<i>Contacts</i>", "Message works", I18n.t("member.coworker_goals.after", titles: "Form"),
                                 I18n.t("member.coworker_goals.covers"))
    goal = Coworkers::Goal.sole
    post goal_member_coworker_chat_path, params: { goal_id: goal.id, decision: "maybe" }
    expect(response).to have_http_status(:unprocessable_content)
    # Each task becomes a ticket through the ordinary creation, one after the other.
    allow_n_plus_one { post goal_member_coworker_chat_path, params: { goal_id: goal.id, decision: "approve" } }
    expect(flash[:notice]).to eq(I18n.t("member.coworker_goals.saved.approved"))
    card = chat.at_css("[data-test='coworker-goal']")
    expect(card.css("a").map { |link| link["href"] }).to eq(goal.tasks.reload.pluck(:ticket_id).map { |id| member_ticket_path(id) })
    expect(card.at_css("[data-test='goal-approve']")).to be_nil
    post goal_member_coworker_chat_path, params: { goal_id: goal.id, decision: "decline" }
    expect(flash[:alert]).to eq(I18n.t("member.coworker_goals.unavailable"))
  end

  it "shows the answer of a colleague and, below it, the one of the lead it passed the work to" do
    pairing.pair(confirmed: true)
    team = Coworkers::Teams::Manage.call(account:, organization:, action: :create, name: "Clubbel").value
    project = create(:project, organization:, key: "CLUB")
    Coworkers::Teams::Manage.call(account:, organization:, action: :link, team_id: team.id, project_id: project.id)
    # Each change of the team repeats every permission check on purpose.
    ada, teo = allow_n_plus_one do
      %w[Ada Teo].map do |name|
        Coworkers::Teams::Manage.call(account:, organization:, action: :add_role, team_id: team.id, name:, instructions: "Work", project_ids: [ project.id ]).value
      end
    end
    Coworkers::Teams::Manage.call(account:, organization:, action: :report_to, team_id: team.id, puck_id: teo.id, supervisor_id: ada.id,
                                  expected_version: team.reload.hierarchy_version)
    channel = "puck-#{teo.id}"
    token = Coworkers::Rooms::History.call(account:, organization:, channel:).value.token
    message = Coworkers::Rooms::Post.call(account:, organization:, channel:, body: "Make a page", token:).value
    Coworkers::Teams::Direct.call(message:, actor: teo, commands: [ { "action" => "pass_to_lead", "reason" => "A new page" } ])
    Coworkers::Turn.find_by!(puck: teo).update!(status: "answered", reply: "I told Ada.", answered_at: Time.current, attempts: 1, attempt_id: SecureRandom.uuid)
    get member_coworker_chat_path(channel:)
    html = Nokogiri::HTML5(response.body)
    first, second = html.css("[data-test='director-turn']").to_a
    expect(first.text).to include("I told Ada.", I18n.t("#{scope}.pass_to_lead", name: "Ada"), "A new page")
    expect(second.text).to include(I18n.t("#{scope}.waiting", name: "Ada"))
    expect(html.at_css("#room-privacy").text).to include(I18n.t("member.coworker_chat.puck_notice"))
  end

  it "shows work a lead proposed on its own, with who does it and why" do
    create(:ticket_status, organization:, category: :open) if organization.ticket_statuses.none?
    create(:ticket_priority, organization:) if organization.ticket_priorities.none?
    team = Coworkers::Teams::Manage.call(account:, organization:, action: :create, name: "Clubbel").value
    project = create(:project, organization:, key: "CLUB")
    Coworkers::Teams::Manage.call(account:, organization:, action: :link, team_id: team.id, project_id: project.id)
    lead = Coworkers::Teams::Manage.call(account:, organization:, action: :add_role, team_id: team.id, name: "Ada", instructions: "Lead",
                                         project_ids: [ project.id ]).value
    tasks = [ { "title" => "Page", "outcome" => "It opens", "team" => "Clubbel", "project" => "CLUB", "folder" => "app", "after" => [] } ]
    goal = Coworkers::Goals::Propose.call(account:, organization:, lead:, title: "More work", outcome: "Outside the goal", tasks:).value
    expect(chat.at_css("[data-test='lead-goals']").text).to include("More work", I18n.t("member.coworker_goals.approve"))
    post goal_member_coworker_chat_path, params: { goal_id: goal.id, decision: "approve" }
    task = goal.tasks.reload.sole
    expect(chat.at_css("[data-test='goal-task-state']").text).to include(I18n.t("member.coworker_goals.nobody"))
    Coworkers::Goals::Shape.call(lead:, account:, command: { "action" => "assign_task", "task" => Ticketing::Ticket.find(task.ticket_id).code,
                                                              "role" => "Ada", "reason" => "She knows the page" })
    expect(chat.at_css("[data-test='goal-task']").text).to include(I18n.t("member.coworker_goals.task_states.open"), "Ada", "She knows the page")
    task.reload.update!(status: "blocked", waits_for: "lead")
    task.events.create!(kind: "resumed", note: "mac:tests_red")
    task.events.create!(kind: "resumed", note: "mac:unknown_code")
    expect(chat.at_css("[data-test='goal-task']").text).to include(I18n.t("member.coworker_goals.mac.tests_red"), I18n.t("member.coworker_goals.mac.other"))
    expect(chat.at_css("[data-test='goal-task-waits']").text).to eq(I18n.t("member.coworker_goals.waits_for.lead"))
    expect(chat.at_css("[data-test='task-resume']")).to be_nil
    task.update!(waits_for: "owner")
    expect(chat.css("[data-test='task-resume'], [data-test='task-drop']").size).to eq(2)
    post task_member_coworker_chat_path, params: { task_id: task.id, decision: "resume", note: "" }
    expect(flash[:alert]).to eq(I18n.t("member.coworker_goals.task_unavailable"))
    post task_member_coworker_chat_path, params: { task_id: task.id, decision: "resume", note: "Use blue" }
    expect(flash[:notice]).to eq(I18n.t("member.coworker_goals.answered"))
    expect(chat.at_css("[data-test='goal-task']").text).to include("Use blue", I18n.t("member.coworker_goals.task_states.open"))
    goal.update!(status: "completed")
    expect(chat.at_css("[data-test='lead-goals']")).to be_nil
  end

  it "undoes an untouched team and explains when it is too late" do
    pairing.pair(confirmed: true)
    # At most ten commands, and each one repeats every permission check on purpose.
    allow_n_plus_one { answer(ask, "Done", open_team("One"), open_team("Two")) }
    first, second = Coworkers::TeamChange.order(:position).to_a
    allow_n_plus_one { post undo_member_coworker_chat_path, params: { change_id: first.id } }
    expect(response).to redirect_to(member_coworker_chat_path(channel: "director"))
    expect(flash[:notice]).to eq(I18n.t("#{scope}.undone"))
    expect(chat.at_css("[data-test='director-turn']").text).to include(I18n.t("#{scope}.removed"))
    Coworkers::Teams::Manage.call(account:, organization:, action: :link, team_id: second.team_id, project_id: create(:project, organization:).id)
    post undo_member_coworker_chat_path, params: { change_id: second.id }
    expect(flash[:alert]).to eq(I18n.t("#{scope}.too_late"))
    expect(Coworkers::Team.where(organization:).pluck(:name)).to eq([ "Two" ])
    post undo_member_coworker_chat_path, params: { change_id: SecureRandom.uuid }
    expect(response).to have_http_status(:not_found)
  end
end
