# frozen_string_literal: true

require "rails_helper"

RSpec.describe "Team lead memory review from the Mac", type: :request do
  let(:organization) { create(:organization) }
  let(:account) { create(:membership, organization:, role: :owner).account }
  let(:project) { create(:project, organization:, key: "CLUB") }
  let(:team) { manage(:create, name: "Clubbel") }
  let(:secret) { SecureRandom.hex(32) }
  let!(:device) { Coworkers::MacPairing.new(account:, organization:, token: secret).pair(confirmed: true).value.device }
  let(:attempt) { SecureRandom.uuid }
  let(:headers) do
    token = Accounts::ApiTokens::Issue.call(account:, organization:, name: "Mac lead").value.fetch(:secret)
    { "Authorization" => "Bearer #{token}" }
  end
  let(:lead) { manage(:add_role, team_id: team.id, name: "Ada", instructions: "Lead the squad", project_ids: [ project.id ]) }
  let(:role) do
    manage(:add_role, team_id: team.id, name: "Teo", instructions: "Test the site", project_ids: [ project.id ]).tap do |puck|
      manage(:report_to, team_id: team.id, puck_id: puck.id, supervisor_id: lead.id, expected_version: team.reload.hierarchy_version)
    end
  end
  let(:run) do
    scope = Coworkers::Scope.capture(account:, organization:, puck: role, project_id: project.id, parent: nil,
                                    mandate: { "listed" => true, "project_ids" => [ project.id ] })
    role.runs.create!(kind: "chat", status: "completed", input: "Test it", account:, scope:, context: {})
  end
  let(:room) { { account:, organization:, team_id: team.id, project_id: project.id } }

  around do |example|
    previous = ENV["COWORKERS_ENABLED"]
    ENV["COWORKERS_ENABLED"] = "true"
    host! "127.0.0.1"
    example.run
  ensure
    ENV["COWORKERS_ENABLED"] = previous
  end

  before { manage(:link, team_id: team.id, project_id: project.id) }

  def manage(action, **options)
    result = Coworkers::Teams::Manage.call(account:, organization:, action:, **options)
    raise result.error if result.err?

    result.value
  end

  def suggest(**options)
    result = Coworkers::Knowledge::Suggest.call(**room, title: "Forms", body: "Test every form twice", source: "Contact form test",
                                                run_id: run.id, **options)
    raise result.error if result.err?

    Coworkers::KnowledgeEntry.find(result.value.id)
  end

  def request_mac(operation, values, status: :ok)
    Prosopite.finish
    Prosopite.scan
    post "/cli/v1/coworkers/macs/#{device.id}/#{operation}", params: { device_token: secret, **values }, headers:, as: :json
    expect(response).to have_http_status(status)
    response.parsed_body["data"]
  end

  def turn(id = attempt) = request_mac(:turn, { attempt_id: id }).fetch("turn")

  def answer(taken, action: "approve_memory", commands: [ { action:, reason: "It caught a real error" } ], **options)
    request_mac(:answer, { turn_id: taken.fetch("id"), attempt_id: attempt, reply: "Done.", commands: }, **options)
  end

  def current = Coworkers::Knowledge::Browse.call(**room).value.entries

  it "wakes the lead without a message and lets the whole squad use what it approves" do
    entry = suggest
    taken = turn
    expect(taken).to include("role" => "reviewer", "team" => "Clubbel", "name" => "Ada", "current" => [],
                             "memory" => include("title" => "Forms", "author" => "Teo", "source" => "Contact form test", "scope" => "project"))
    expect(current).to be_empty
    receipt = answer(taken)
    expect(receipt["changes"]).to eq([ { "action" => "approve_memory", "status" => "applied", "refusal" => nil } ])
    expect(answer(taken)).to eq(receipt)
    expect(current.sole).to have_attributes(id: entry.id, author_name: "Teo", reviewer_name: "Ada", reviewed_by_role: true,
                                            review_note: "It caught a real error")
    expect(turn(SecureRandom.uuid)).to be_nil
    memo = Coworkers::Scope.prepare_knowledge(account:, organization:, run_id: run.id).value.read(account:, organization:).value
    expect(memo.entries.sole.body).to eq("Test every form twice")
  end

  it "keeps a refused memory in the history" do
    entry = suggest
    expect(answer(turn, action: "reject_memory")["changes"].sole).to include("action" => "reject_memory", "status" => "applied")
    expect(entry.reload).to have_attributes(status: "rejected", reviewer_puck_id: lead.id)
    expect(current).to be_empty
  end

  it "shows the lead the text a new version replaces" do
    first = suggest
    answer(turn)
    suggest(body: "Test every form three times", previous_id: first.id, expected_version: 1)
    expect(turn(SecureRandom.uuid)).to include("memory" => include("replaces" => "Test every form twice"))
  end

  it "leaves a memory learned from outside text to a person" do
    run.tool_calls.create!(call_id: "1", name: "get_ticket", args_digest: "x", result: { ok: true })
    entry = suggest
    expect(entry).to be_external
    expect(turn).to be_nil
    result = Coworkers::Knowledge::Decide.call(**room, id: entry.id, version: 1, confirmed: true, command: "approve", lead:)
    expect(result).to be_err
    expect(Coworkers::Knowledge::Decide.call(**room, id: entry.id, version: 1, confirmed: true, command: "approve")).to be_ok
    expect(current.sole).to have_attributes(external: true, reviewed_by_role: false)
  end

  it "lets a lead decide only for its own team and never retire" do
    entry = suggest
    other = manage(:create, name: "LegalBloom")
    stranger = manage(:add_role, team_id: other.id, name: "Eva", instructions: "Lead")
    decide = ->(**options) { Coworkers::Knowledge::Decide.call(**room, id: entry.id, version: 1, confirmed: true, command: "approve", **options) }
    expect(decide.call(lead: stranger)).to be_err
    expect(decide.call(lead: role)).to be_err
    expect(decide.call(lead:)).to be_ok
    expect(decide.call(lead:, command: "retire")).to be_err
    expect(decide.call(command: "retire")).to be_ok
    expect(current).to be_empty
  end

  it "forgets the review when a person decides first" do
    entry = suggest
    Coworkers::Knowledge::Decide.call(**room, id: entry.id, version: 1, confirmed: true, command: "reject")
    expect(turn).to be_nil
    expect(Coworkers::Turn.sole.status).to eq("failed")
  end

  it "ends the turn and leaves the memory waiting when the decision is no longer possible" do
    entry = suggest
    taken = turn
    run.update!(proposal_superseded: true)
    expect(answer(taken)["changes"].sole).to include("status" => "refused")
    expect(entry.reload.status).to eq("pending")
  end

  it "refuses a malformed decision" do
    suggest
    taken = turn
    [ [], [ "approve" ], [ { action: "approve_memory" } ], [ { action: "retire", reason: "x" } ], [ { action: "approve_memory", reason: " " } ],
      [ { action: "approve_memory", reason: "a" }, { action: "reject_memory", reason: "b" } ] ].each do |commands|
      answer(taken, commands:, status: :unprocessable_content)
    end
    expect(Coworkers::Turn.sole.status).to eq("waiting")
  end

  it "asks nobody when a person proposes or no Mac is paired" do
    suggest(run_id: run.id).then { |entry| Coworkers::Turn.where(knowledge_entry_id: entry.id).delete_all }
    Coworkers::Knowledge::Suggest.call(**room, title: "Mine", body: "Text", source: "Me")
    device.update!(revoked_at: Time.current)
    suggest(title: "Later")
    expect(Coworkers::Turn.count).to eq(0)
  end
end
