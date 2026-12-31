# frozen_string_literal: true

require "rails_helper"

RSpec.describe "Local Mac director desk", type: :request do
  let(:organization) { create(:organization) }
  let(:membership) { create(:membership, organization:, role: :owner) }
  let(:account) { membership.account }
  let(:context) { { account:, organization:, channel: "director" } }
  let(:secret) { SecureRandom.hex(32) }
  let(:pairing) { Coworkers::MacPairing.new(account:, organization:, token: secret) }
  let!(:device) { pairing.pair(confirmed: true).value.device }
  let(:attempt) { SecureRandom.uuid }
  let(:headers) do
    token = Accounts::ApiTokens::Issue.call(account:, organization:, name: "Mac director").value.fetch(:secret)
    { "Authorization" => "Bearer #{token}" }
  end
  let(:open_team) do
    { action: "open_team", name: "LegalBloom", reason: "The website needs a squad", lead: { name: "Ada", instructions: "Lead the website" } }
  end

  around do |example|
    previous = ENV["COWORKERS_ENABLED"]
    ENV["COWORKERS_ENABLED"] = "true"
    host! "127.0.0.1"
    example.run
  ensure
    ENV["COWORKERS_ENABLED"] = previous
  end

  def fresh_scan
    Prosopite.finish
    Prosopite.scan
  end

  def history
    fresh_scan
    Coworkers::Rooms::History.call(**context).value
  end

  def write(text, **options)
    result = Coworkers::Rooms::Post.call(**context, body: text, token: history.token, **options)
    raise result.error if result.err?

    result.value
  end

  def request_mac(operation, values = {}, status: :ok)
    fresh_scan
    post "/cli/v1/coworkers/macs/#{device.id}/#{operation}", params: { device_token: secret, **values }, headers:, as: :json
    expect(response).to have_http_status(status)
    response.parsed_body["data"]
  end

  def turn(id = attempt) = request_mac(:turn, { attempt_id: id }).fetch("turn")

  def answer(taken, reply: "I opened the squad.", commands: [], attempt_id: attempt, **options)
    request_mac(:answer, { turn_id: taken.fetch("id"), attempt_id:, reply:, commands: }, **options)
  end

  it "hands the message to the Mac with the teams and earlier conversation" do
    expect(turn).to be_nil
    team = Coworkers::Teams::Manage.call(account:, organization:, action: :create, name: "Clubbel").value
    project = create(:project, organization:, key: "CLUB")
    Coworkers::Teams::Manage.call(account:, organization:, action: :link, team_id: team.id, project_id: project.id)
    write("Who works on Clubbel?")
    answer(turn, reply: "The Clubbel squad.")
    write("Organize LegalBloom")
    expect(turn(SecureRandom.uuid)).to include("message" => "Organize LegalBloom",
      "history" => [ { "message" => "Who works on Clubbel?", "reply" => "The Clubbel squad." } ],
      "teams" => [ { "name" => "Clubbel", "projects" => [ "CLUB" ], "roles" => [] } ],
      "project_ids" => { "CLUB" => project.id }, "project_names" => { "CLUB" => project.name })
  end

  it "applies the answer once and shows it in the conversation" do
    message = write("Organize LegalBloom")
    taken = turn
    first = answer(taken, commands: [ open_team ])
    expect(first).to include("status" => "answered", "changes" => [ include("action" => "open_team", "status" => "applied") ])
    expect(answer(taken, commands: [ open_team ])).to eq(first)
    answer(taken, reply: "Something else", commands: [], status: :conflict)
    expect(Coworkers::Team.where(organization:).pluck(:name)).to eq([ "LegalBloom" ])
    expect(turn(SecureRandom.uuid)).to be_nil
    page = history
    expect(page.turns.fetch(message.id)).to have_attributes(status: "answered", reply: "I opened the squad.")
    expect(page.changes.fetch(message.id).sole.reason).to eq("The website needs a squad")
  end

  it "gives an abandoned message to a new attempt and stops after three" do
    write("Organize LegalBloom")
    taken = turn
    expect(turn(SecureRandom.uuid)).to be_nil
    expect(turn).to eq(taken)
    second = SecureRandom.uuid
    travel 6.minutes do
      expect(turn(second)).to include("id" => taken.fetch("id"))
      answer(taken, commands: [ open_team ], status: :conflict)
    end
    travel(12.minutes) { expect(turn(SecureRandom.uuid)).to be_present }
    travel(18.minutes) { expect(turn(SecureRandom.uuid)).to be_nil }
    expect(Coworkers::Turn.sole).to have_attributes(status: "failed", attempts: 3)
    expect(Coworkers::Team.where(organization:)).to be_empty
  end

  it "refuses a malformed answer and keeps the message waiting" do
    write("Organize LegalBloom")
    taken = turn
    [ { reply: " " }, { reply: "a" * 8001 }, { reply: [ "x" ] }, { commands: "open" } ].each do |fields|
      answer(taken, **fields, status: :unprocessable_content)
    end
    request_mac(:turn, { attempt_id: "nope" }, status: :unprocessable_content)
    request_mac(:answer, { turn_id: taken.fetch("id"), attempt_id: attempt, reply: "Hi", commands: [], account_id: account.id },
                status: :unprocessable_content)
    expect(Coworkers::Turn.sole.status).to eq("waiting")
  end

  it "forgets a deleted message and one from a person who left" do
    write("Organize LegalBloom").update!(deleted_at: Time.current)
    expect(turn).to be_nil
    write("Organize Clubbel")
    taken = turn
    membership.update!(role: :member)
    answer(taken, commands: [ open_team ], status: :forbidden)
    expect(Coworkers::Team.where(organization:)).to be_empty
  end

  it "lets a team lead answer in the team and create the role it needs" do
    team = Coworkers::Teams::Manage.call(account:, organization:, action: :create, name: "Clubbel").value
    project = create(:project, organization:, key: "CLUB")
    Coworkers::Teams::Manage.call(account:, organization:, action: :link, team_id: team.id, project_id: project.id)
    lead = Coworkers::Teams::Manage.call(account:, organization:, action: :add_role, team_id: team.id, name: "Ada",
                                         instructions: "Lead the squad", project_ids: [ project.id ]).value
    context[:channel] = "team-#{team.id}"
    message = write("Someone must test the site", mention: "lead")
    taken = turn
    expect(taken).to include("role" => "lead", "team" => "Clubbel", "name" => "Ada", "instructions" => "Lead the squad",
                             "projects" => [ "CLUB" ], "roles" => [], "message" => "Someone must test the site")
    role = { action: "add_role", name: "Teo", reason: "Nobody tests", instructions: "Test the site", projects: [ "CLUB" ] }
    expect(answer(taken, reply: "Teo will test it.", commands: [ role, open_team ])["changes"].pluck("status")).to eq(%w[applied refused])
    page = history
    expect(page.turns.fetch(message.id)).to have_attributes(reply: "Teo will test it.", puck_id: lead.id)
    expect(page.names.fetch(team.roles.find_by!(name: "Teo").id)).to eq("Teo")
    write("Add a designer", mention: "lead")
    Coworkers::Teams::Manage.call(account:, organization:, action: :add_role, team_id: team.id, name: "Second", instructions: "Lead")
    expect(turn(SecureRandom.uuid)).to be_nil
    expect(Coworkers::Turn.order(:created_at).last.status).to eq("failed")
  end

  it "creates no turn without a paired Mac or for an information-only message" do
    write("Just so you know", mention: "inform")
    pairing.disconnect(device.id)
    write("Organize LegalBloom")
    expect(Coworkers::Turn.count).to eq(0)
  end
end
