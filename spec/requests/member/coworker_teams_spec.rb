# frozen_string_literal: true

require "rails_helper"

RSpec.describe "Coworker team pages (CYRA-1510)", type: :request do
  include_context "with a goal on a paired Mac"

  let(:password) { SecureRandom.hex(16) + "Aa1!" }
  let(:account) do
    create(:account, password:, password_confirmation: password).tap { |person| create(:membership, organization:, account: person, role: :owner) }
  end

  before { post login_path, params: { email: account.email, password: } }

  def page(path)
    allow_n_plus_one { get path }
    expect(response).to have_http_status(:ok)
    Nokogiri::HTML(response.body)
  end

  def change(command, **attributes)
    allow_n_plus_one do
      patch member_coworker_hierarchy_path, params: { team_id: team.id, command:, confirm: "1", expected_version: team.reload.hierarchy_version, **attributes }
    end
  end

  it "links the five pages of the team and lists its people with what they do" do
    html = page(member_coworker_team_path(team.id))
    links = html.css('[data-test^="team-tab-"]').map { |link| link["href"] }
    expect(links).to eq([ member_coworker_chat_path(channel: "team-#{team.id}"), member_coworker_team_path(team.id, tab: "agents"),
                          member_coworker_team_path(team.id, tab: "projects"), member_coworker_team_path(team.id, tab: "work"),
                          member_coworker_knowledge_path(team_id: team.id) ])
    rows = html.css('[data-test="team-agent"]').map { |row| row.text.squish }
    expect(rows).to contain_exactly(include("Ada"), include("Teo", "Ada"))
    expect(html.at_css(%([data-test="team-agent"] a[href="#{member_coworker_chat_path(channel: "puck-#{teo.id}")}"]))).to be_present
  end

  it "shows six teams in the menu, chosen by use, plus the open one, and folds the others" do
    names = (1..8).map { |number| "Atlas #{number}" }
    others = allow_n_plus_one { names.map { |name| manage(:create, name:) } }
    goal = approve("Form")
    allow_n_plus_one { Coworkers::Turn.open_work(goal, puck_id: teo.id).update!(status: "answered", reply: "Done.", attempt_id: SecureRandom.uuid, attempts: 1, answered_at: 1.minute.ago) }
    menu = page(member_coworker_team_path(others.last.id)).at_css('[data-test="coworkers-sidebar"] [data-test="coworkers-teams"]')
    folded = menu.css('[data-test="coworkers-other-teams"] a').map { |link| link.text.strip }
    expect(menu.css("a").map { |link| link.text.strip } - folded).to eq(names.first(5) + [ names.last, "Clubbel" ])
    expect(folded).to eq(names[5..6])
    expect(menu.at_css('[aria-current="page"]').text.strip).to eq(names.last)
  end

  it "shows in the chat of a colleague what they worked on, only for the viewer's own tasks" do
    approve("Form")
    task = tasks.first
    allow_n_plus_one do
      Coworkers::TaskAttempt.create!(id: SecureRandom.uuid, task:, puck: teo, device_id: device.id, status: "delivered", note: "Form is ready", evidence: "Tests pass",
                                     expires_at: 1.minute.from_now, finished_at: Time.current)
    end
    path = member_coworker_chat_path(channel: "puck-#{teo.id}")
    expect(page(path).css('[data-test="puck-attempt"]').sole.text).to include("Form", "Form is ready")
    expect(page(member_coworker_chat_path(channel: "puck-#{lead.id}")).css('[data-test="puck-attempt"]')).to be_empty
    Coworkers::Task.where(id: task.id).update_all(account_id: create(:account).id)
    expect(page(path).css('[data-test="puck-attempt"]')).to be_empty
  end

  it "folds nothing when the teams are few" do
    expect(page(member_coworker_team_path(team.id)).at_css('[data-test="coworkers-other-teams"]')).to be_nil
  end

  it "keeps the same tabs on the chat and on the memory of the team" do
    [ member_coworker_chat_path(channel: "team-#{team.id}"), member_coworker_knowledge_path(team_id: team.id) ].each do |path|
      expect(page(path).css('[data-test^="team-tab-"]').size).to eq(5)
    end
    expect(page(member_coworker_chat_path(channel: "director")).css('[data-test^="team-tab-"]')).to be_empty
  end

  it "gives a project, takes it back and returns to the page of the team" do
    extra = create(:project, organization:, key: "EXTR")
    change("link", project_id: extra.id, back: "projects")
    expect(response).to redirect_to(member_coworker_team_path(team.id, tab: "projects"))
    create(:ticket, organization:, project: extra, status: organization.ticket_statuses.category_open.first)
    row = page(member_coworker_team_path(team.id, tab: "projects")).at_css("[data-test='team-project-#{extra.id}']")
    expect(row.text.squish).to include(extra.name, "EXTR", "1")
    change("unlink", project_id: extra.id, back: "projects")
    expect(team.links.pluck(:project_id)).to eq([ project.id ])
  end

  it "adds, suspends and restores a Puck from the page of the team" do
    change("add_role", name: "Mia", instructions: "Test", project_ids: [ project.id ], back: "agents")
    expect(response).to redirect_to(member_coworker_team_path(team.id, tab: "agents"))
    change("disable", puck_id: teo.id, back: "agents")
    row = page(member_coworker_team_path(team.id)).css('[data-test="team-agent"]').find { |item| item.text.include?("Teo") }
    expect(row.text).to include(I18n.t("member.coworker_hierarchy.paused"))
    expect(row.at_css("[data-test='hierarchy-enable-#{teo.id}']")).to be_present
  end

  it "opens the page of a new team on its projects and ignores an unknown way back" do
    allow_n_plus_one { patch member_coworker_hierarchy_path, params: { command: "create", name: "Web", confirm: "1", back: "projects" } }
    created = Coworkers::Team.find_by!(name: "Web")
    expect(response).to redirect_to(member_coworker_team_path(created.id, tab: "projects"))
    html = page(member_coworker_team_path(created.id, tab: "projects"))
    expect(html.at_css('[data-test="team-projects-empty"]')).to be_present
    expect(html.at_css('[data-test="hierarchy-add"]')).to be_nil
    change("disable", puck_id: teo.id, back: "https://example.com")
    expect(response).to redirect_to(member_coworker_hierarchy_path(team_id: team.id, view: "tree"))
  end

  it "lists only the tickets of the team, open ones first, with search and filter" do
    done = organization.ticket_statuses.category_done.first
    allow_n_plus_one do
      create(:ticket, organization:, project:, title: "Closed form", status: done)
      create(:ticket, organization:, project:, title: "Contact form", status: organization.ticket_statuses.category_open.first)
      create(:ticket, organization:, project: create(:project, organization:), title: "Elsewhere")
    end
    titles = ->(**params) { page(member_coworker_team_path(team.id, tab: "work", **params)).css('[data-test="team-ticket-title"]').map { |item| item.text.strip } }
    expect(titles.call).to eq([ "Contact form", "Closed form" ])
    expect(titles.call(q: "contact")).to eq([ "Contact form" ])
    expect(titles.call(category: "done")).to eq([ "Closed form" ])
    expect(titles.call(category: "nonsense").size).to eq(2)
    expect(titles.call(q: "zzz")).to be_empty
  end

  it "is read-only for a member and hides the teams of others" do
    create(:project_membership, account:, project:)
    organization.memberships.find_by!(account:).update!(role: :member)
    html = page(member_coworker_team_path(team.id))
    expect(html.css('[data-test="team-agent"]').size).to eq(2)
    expect(html.to_s).not_to include("hierarchy-add", "hierarchy-edit")
    expect(page(member_coworker_team_path(team.id, tab: "projects")).to_s).not_to include("team-give", "team-take")
    get member_coworker_team_path(SecureRandom.uuid)
    expect(response).to have_http_status(:not_found)
  end

  it "never names a task on a project the person can no longer open" do
    approve("Form")
    task = tasks.first
    task.update!(puck: teo)
    row = -> { page(member_coworker_team_path(team.id)).css('[data-test="team-agent"]').find { |item| item.at_css("h2").text == "Teo" }.at_css("p").text }
    expect(row.call).to include("Form")
    create(:project_membership, account:, project:)
    organization.memberships.find_by!(account:).update!(role: :member)
    Coworkers::Task.where(id: task.id).update_all(project_id: create(:project, organization:).id)
    expect(row.call).to include(I18n.t("member.coworkers.office_crew.assigned"))
    expect(row.call).not_to include("Form")
  end

  it "only serves the person's own computer" do
    get member_coworker_team_path(team.id), env: { "REMOTE_ADDR" => "203.0.113.1" }
    expect(response).to have_http_status(:not_found)
    get member_coworker_approvals_path, env: { "REMOTE_ADDR" => "203.0.113.1" }
    expect(response).to have_http_status(:not_found)
  end

  describe "organization chart" do
    it "shows every team under the director, also the empty ones, without the teams of others" do
      manage(:create, name: "Web")
      other = create(:membership, organization:, role: :admin).account
      hidden = Coworkers::Team.create!(organization:, created_by: other, name: "Secret")
      hidden.memberships.create!(membership: organization.memberships.find_by!(account: other))
      html = page(member_coworker_hierarchy_path(view: "all"))
      cards = html.css('[data-test="chart-team"]').map { |card| card.text.squish }
      expect(cards).to contain_exactly(include("Clubbel", "Ada", "Teo"), include("Web"))
      expect(html.at_css('[data-test="chart-director"]')["href"]).to eq(member_coworker_chat_path(channel: "director"))
    end

    it "draws a tree: each person hangs from their lead, one level per row" do
      html = page(member_coworker_hierarchy_path(view: "all"))
      lead = html.css('[data-test="chart-team"] > ul > [data-test="chart-person"]').sole
      expect(lead.at_css('> [data-test="chart-square"]').text).to include("Ada")
      expect(lead.css('> ul > [data-test="chart-person"]').sole.text).to include("Teo")
      expect(html.css('[data-test="chart-level"]').size).to eq(4)
    end

    it "keeps a Puck without projects on its team and links it to the team page" do
      manage(:create, name: "Web")
      web = Coworkers::Team.find_by!(name: "Web")
      Coworkers::Puck.insert_all!([ teo.attributes.except("id", "created_at", "updated_at").merge("team_id" => web.id, "name" => "Zoe") ])
      square = page(member_coworker_hierarchy_path(view: "all")).css('[data-test="chart-person"] > [data-test="chart-square"]').find { |link| link.text.include?("Zoe") }
      expect(square.text).to include(I18n.t("member.coworker_teams.no_project"))
      expect(square["href"]).to eq(member_coworker_team_path(web.id, tab: "agents"))
      organization.memberships.find_by!(account:).update!(role: :member)
      expect(page(member_coworker_hierarchy_path(view: "all")).at_css('[data-test="chart"]').text).not_to include("Zoe")
    end

    it "opens the new team form when the menu asks for it" do
      expect(page(member_coworker_hierarchy_path(view: "all", new: "1")).at_css('[data-ui--dialog-open-value="true"] [data-test="hierarchy-new-team"]')).to be_present
      expect(page(member_coworker_hierarchy_path(view: "all")).at_css('[data-ui--dialog-open-value="true"]')).to be_nil
    end
  end

  describe "approvals" do
    def propose
      Coworkers::Goals::Propose.call(account:, organization:, title: "Contacts", outcome: "People write to us", tasks: [
        { "title" => "Form", "outcome" => "It works", "team" => "Clubbel", "project" => "CLUB", "folder" => "app/contact", "after" => [] }
      ]).value
    end

    it "decides a goal, counts it in the menu and comes back" do
      goal = propose
      html = page(member_coworker_approvals_path)
      expect(html.at_css('[data-test="approvals-goal"]').text).to include("Contacts", "Form")
      expect(html.at_css('[data-test="coworkers-approvals-count"]').text.strip).to eq("1")
      allow_n_plus_one { post goal_member_coworker_chat_path, params: { goal_id: goal.id, decision: "approve", back: "approvals" } }
      expect(response).to redirect_to(member_coworker_approvals_path)
      expect(goal.reload).to be_approved
      expect(page(member_coworker_approvals_path).at_css('[data-test="approvals-empty"]')).to be_present
    end

    it "leaves out a goal on a project the person can no longer open" do
      goal = propose
      waiting = ->(projects) { Coworkers::Goals::Waiting.new(account:, organization:, projects:) }
      expect(waiting.call(Projects::Project.where(id: project.id)).goals).to eq([ goal ])
      expect(waiting.call(Projects::Project.none)).to have_attributes(goals: [], count: 0)
    end

    it "answers only the tasks that wait for the person" do
      approve("Form", "Mail", chain: false)
      form, mail = tasks
      form.update!(status: "blocked", waits_for: "owner", puck: teo)
      mail.update!(status: "blocked", waits_for: "lead", puck: teo)
      cards = page(member_coworker_approvals_path).css('[data-test="approvals-question"]')
      expect(cards.sole.text).to include("Form")
      allow_n_plus_one { post task_member_coworker_chat_path, params: { task_id: form.id, decision: "resume", note: "Use the public address", back: "approvals" } }
      expect(response).to redirect_to(member_coworker_approvals_path)
      expect(form.reload.status).to eq("open")
    end

    it "opens empty for a customer, who has no teams" do
      organization.memberships.find_by!(account:).update!(role: :customer)
      expect(page(member_coworker_approvals_path).at_css('[data-test="approvals-empty"]')).to be_present
    end

    it "never shows the goals of another person" do
      propose
      Coworkers::Goal.update_all(account_id: create(:membership, organization:, role: :admin).account.id)
      expect(page(member_coworker_approvals_path).at_css('[data-test="approvals-empty"]')).to be_present
    end
  end

  describe "menu and search" do
    it "offers a new team, a new Puck for each team with projects, and a chat" do
      manage(:create, name: "Web")
      menu = page(member_coworker_overview_path).at_css('[data-test="coworkers-sidebar"]')
      expect(menu.css('[data-test="coworkers-add-item"]').map { |link| link["href"] }).to eq(
        [ member_coworker_hierarchy_path(view: "all", new: 1), member_coworker_team_path(team.id, tab: "agents", new: 1), member_coworker_chat_path ]
      )
    end

    it "finds teams and Puckies, and nothing from another computer" do
      html = page(member_search_path(q: "clubbel"))
      expect(html.at_css('[data-test="global-search-group-coworkers"]').to_s).to include(member_coworker_team_path(team.id))
      expect(page(member_search_path(q: "teo")).at_css('[data-test="global-search-group-coworkers"]').to_s).to include("puck-#{teo.id}")
      allow_n_plus_one { get member_search_path(q: "clubbel"), env: { "REMOTE_ADDR" => "203.0.113.1" } }
      expect(response.body).not_to include("global-search-group-coworkers")
    end
  end
end
