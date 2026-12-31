# frozen_string_literal: true

require "rails_helper"

RSpec.describe "The Mac app shows every page of the coworkers", type: :request do
  include_context "with a goal on a paired Mac"

  def workspace = request_mac(:workspace, {})
  def room(channel) = request_mac(:room, { channel: })
  def organize(command, status: :ok, **values) = request_mac(:organize, { command:, **values }, status:)
  def words(key, **values) = I18n.t(key, locale: account.effective_locale, **values)

  describe "workspace" do
    it "lists the real teams with their people, projects and open tickets" do
      create(:ticket, organization:, project:, status: organization.ticket_statuses.category_open.first)
      page = workspace
      expect(page).to include("organization" => organization.name, "manager" => true)
      expect(page["director"]).to include("channel" => "director", "look" => "19")
      squad = page["teams"].sole
      expect(squad).to include("id" => team.id, "channel" => "team-#{team.id}", "name" => "Clubbel", "favorite" => false)
      expect(squad["projects"].sole).to include("id" => project.id, "key" => "CLUB", "name" => project.name, "open" => 1)
      expect(squad["people"].map { |person| person.values_at("name", "supervisor_id") }).to eq([ [ "Ada", nil ], [ "Teo", lead.id ] ])
      expect(squad["people"]).to all(include("look" => match(/\A\d\d\z/), "state" => "idle", "label" => be_present))
    end

    it "counts apart the work in progress and the work under review" do
      moving = create(:ticket_status, organization:, category: :in_progress)
      review = create(:ticket_status, organization:, category: :in_progress, review_gate: true)
      statuses = [ organization.ticket_statuses.category_open.first, moving, moving, review ]
      allow_n_plus_one { statuses.each { |status| create(:ticket, organization:, project:, status:) } }
      expect(workspace["teams"].sole["projects"].sole).to include("open" => 4, "progress" => 2, "review" => 1)
    end

    it "shows a team that has no projects and no people yet" do
      manage(:create, name: "Web")
      expect(workspace["teams"].find { |squad| squad["name"] == "Web" }).to include("people" => [], "projects" => [])
    end

    it "keeps a team of other people out" do
      other = create(:membership, organization:, role: :admin).account
      secret_team = Coworkers::Team.create!(organization:, created_by: other, name: "Secret")
      secret_team.memberships.create!(membership: organization.memberships.find_by!(account: other))
      expect(workspace.to_json).not_to include("Secret")
    end
  end

  describe "room" do
    it "reads and writes the chat of a team, where its lead answers" do
      page = room("team-#{team.id}")
      expect(page).to include("title" => "Clubbel", "messages" => [], "answers" => true)
      request_mac(:say, { channel: "team-#{team.id}", body: "How is it going?", token: page["token"] })
      expect(room("team-#{team.id}")["messages"].sole).to include("body" => "How is it going?", "author" => account.name, "reply" => nil, "waiting" => be_present)
      answer
      expect(room("team-#{team.id}")["messages"].sole).to include("reply" => "Done.", "by" => "Ada", "look" => match(/\A\d\d\z/))
    end

    it "says that a colleague reads but does not answer by itself" do
      channel = "puck-#{teo.id}"
      page = room(channel)
      expect(page["answers"]).to be(false)
      request_mac(:say, { channel:, body: "Hello", token: page["token"] })
      expect(room(channel)["messages"].sole).to include("body" => "Hello", "waiting" => nil)
    end

    it "keeps a favorite" do
      channel = "team-#{team.id}"
      request_mac(:favorite, { channel:, selected: true, token: room(channel)["token"] })
      expect(workspace["teams"].sole["favorite"]).to be(true)
      request_mac(:favorite, { channel:, selected: false, token: room(channel)["token"] })
      expect(workspace["teams"].sole["favorite"]).to be(false)
    end

    it "refuses a room the person cannot open" do
      request_mac(:room, { channel: "team-#{SecureRandom.uuid}" }, status: :not_found)
    end
  end

  describe "tickets" do
    it "lists the tickets of the teams' projects only" do
      mine = create(:ticket, organization:, project:, title: "Contact form")
      create(:ticket, organization:, project: create(:project, organization:, key: "ELSE"), title: "Elsewhere")
      row = request_mac(:tickets, {})["tickets"].sole
      expect(row).to include("code" => mine.code, "title" => "Contact form", "project" => "CLUB", "teams" => [ team.id ],
                             "category" => mine.status.category, "path" => "/member/tickets/#{mine.to_param}")
    end

    it "marks the tickets under review and says when some are left out" do
      stub_const("Coworkers::MacPages::TICKETS", 2)
      review = create(:ticket_status, organization:, category: :in_progress, review_gate: true)
      allow_n_plus_one { [ review, organization.ticket_statuses.category_open.first ].each { |status| create(:ticket, organization:, project:, status:) } }
      page = request_mac(:tickets, {})
      expect(page["tickets"].map { |row| row["review"] }).to contain_exactly(true, false)
      expect(page["more"]).to be(false)
      create(:ticket, organization:, project:)
      expect(request_mac(:tickets, {})).to include("more" => true, "tickets" => have_attributes(size: 2))
    end
  end

  describe "memory" do
    it "adds a rule, approves it and stops using it" do
      page = request_mac(:memory, { team_id: team.id })
      expect(page).to include("rules" => [], "pending" => [], "notes" => [], "manager" => true)
      request_mac(:remember, { team_id: team.id, title: "Tone", body: "Write plainly", token: page["token"] })
      waiting = request_mac(:memory, { team_id: team.id })
      rule = waiting["pending"].sole
      expect(rule).to include("title" => "Tone", "body" => "Write plainly", "author" => account.name)
      decide = ->(command, version: rule["version"]) { { team_id: team.id, id: rule["id"], command:, version:, token: request_mac(:memory, { team_id: team.id })["token"] } }
      request_mac(:review, decide.call("approve", version: 9), status: :conflict)
      request_mac(:review, decide.call("approve"))
      expect(request_mac(:memory, { team_id: team.id })["rules"].sole["title"]).to eq("Tone")
      request_mac(:review, decide.call("retire"))
      expect(request_mac(:memory, { team_id: team.id })).to include("rules" => [], "pending" => [])
    end

    it "shows the rules of the team and of its projects together" do
      scope = { team_id: team.id, project_id: project.id }
      request_mac(:remember, { **scope, title: "Form", body: "Test it first", token: request_mac(:memory, scope)["token"] })
      request_mac(:remember, { team_id: team.id, title: "Tone", body: "Write plainly", token: request_mac(:memory, { team_id: team.id })["token"] })
      page = request_mac(:memory, { team_id: team.id })
      expect(page["pending"].map { |rule| rule.values_at("title", "project_id", "project") }).to eq([ [ "Tone", nil, nil ], [ "Form", project.id, "CLUB" ] ])
      expect(page["more"]).to be(false)
      rule = page["pending"].last
      request_mac(:review, { **scope, id: rule["id"], command: "approve", version: rule["version"], token: rule["token"] })
      expect(request_mac(:memory, { team_id: team.id })["rules"].sole).to include("title" => "Form", "project" => "CLUB")
    end

    it "shows and removes what a colleague learned" do
      approve("Form")
      task = tasks.sole
      attempt = task.attempts.create!(id: SecureRandom.uuid, puck_id: teo.id, device_id: device.id, expires_at: 1.minute.from_now)
      note = Coworkers::MemoryNote.create!(puck: teo, task_attempt_id: attempt.id, body: "Tests live in spec", status: "active")
      expect(request_mac(:memory, { team_id: team.id })["notes"].sole).to include("id" => note.id, "body" => "Tests live in spec", "who" => "Teo")
      request_mac(:forget, { team_id: team.id, id: note.id })
      expect(request_mac(:memory, { team_id: team.id })["notes"]).to be_empty
    end
  end

  describe "meeting" do
    it "is off until the person chooses an hour" do
      expect(request_mac(:meeting, {})).to include("on" => false, "hour" => 9, "minute" => 0, "meetings" => [])
      request_mac(:schedule, { hour: 8, minute: 30, on: true })
      expect(request_mac(:meeting, {})).to include("on" => true, "hour" => 8, "minute" => 30, "next" => be_present)
      request_mac(:schedule, { hour: 25, minute: 0, on: true }, status: :unprocessable_content)
      request_mac(:schedule, { hour: "8", minute: 0, on: true }, status: :unprocessable_content)
    end

    it "reads the summary with the words of the site" do
      approve("Form")
      request_mac(:schedule, { hour: 9, minute: 0, on: true })
      plan = Coworkers::MeetingPlan.sole
      allow_n_plus_one { expect(Coworkers::Meetings::Write.call(plan:, at: plan.next_run_at + 1.minute)).to be_ok }
      line = request_mac(:meeting, {})["meetings"].sole["lines"].sole
      expect(line).to include("title" => "Form", "team" => "Clubbel", "reason" => words("member.coworker_overview.reasons.nobody"), "look" => nil)
      tasks.sole.update!(puck_id: teo.id)
      expect(request_mac(:meeting, {})["meetings"].sole["lines"].sole).to include("look" => Coworkers::Office::Crew.look(teo.id))
    end
  end

  describe "organize" do
    it "creates a team, gives it a project and adds a role" do
      id = organize("create", name: "Web")["id"]
      organize("link", team_id: id, project_id: project.id)
      organize("add_role", team_id: id, name: "Eva", instructions: "Lead", project_ids: [ project.id ], version: Coworkers::Team.find(id).hierarchy_version)
      squad = workspace["teams"].find { |row| row["id"] == id }
      expect(squad["people"].sole["name"]).to eq("Eva")
      expect(squad["projects"].sole["key"]).to eq("CLUB")
      organize("unlink", team_id: id, project_id: project.id)
      expect(workspace["teams"].find { |row| row["id"] == id }["projects"]).to be_empty
    end

    it "puts a new role under its lead at once, or adds nobody" do
      version = team.reload.hierarchy_version
      hire = ->(supervisor, **options) { organize("add_role", team_id: team.id, name: "Eva", instructions: "Test", project_ids: [ project.id ], version:, supervisor_id: supervisor, **options) }
      hire.call(SecureRandom.uuid, status: :not_found)
      expect(workspace["teams"].sole["people"].map { |person| person["name"] }).to eq(%w[Ada Teo])
      hire.call(lead.id)
      expect(workspace["teams"].sole["people"].find { |person| person["name"] == "Eva" }).to include("supervisor_id" => lead.id, "projects" => [ project.id ])
    end

    it "offers only projects the team does not have" do
      spare = create(:project, organization:, key: "SPAR")
      expect(workspace["available"]).to include(include("id" => spare.id, "key" => "SPAR"))
    end

    it "refuses an old page, an unknown command and a person who cannot manage" do
      organize("add_role", team_id: team.id, name: "Eva", instructions: "x", project_ids: [ project.id ], version: 0, status: :conflict)
      organize("recover", team_id: team.id, status: :unprocessable_content)
      organization.memberships.find_by!(account:).update_column(:role, :member)
      organize("create", name: "Web", status: :forbidden)
    end
  end

  it "refuses unknown fields" do
    request_mac(:workspace, { extra: "1" }, status: :unprocessable_content)
    request_mac(:room, {}, status: :unprocessable_content)
    request_mac(:tickets, { team_id: "x" }, status: :unprocessable_content)
  end
end
