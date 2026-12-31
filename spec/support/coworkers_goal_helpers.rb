# frozen_string_literal: true

# A paired Mac, one team with a lead and a colleague, and goals approved by their owner.
module CoworkersGoalHelpers
  def manage(action, **options)
    result = Coworkers::Teams::Manage.call(account:, organization:, action:, **options)
    raise result.error if result.err?

    result.value
  end

  def approve(*titles, chain: true, team: "Clubbel", project: "CLUB")
    previous = []
    tasks = titles.map do |title|
      after, previous = previous, chain ? [ title ] : []
      { "title" => title, "outcome" => "#{title} works", "team" => team, "project" => project, "folder" => "app/contact", "after" => after }
    end
    goal = Coworkers::Goals::Propose.call(account:, organization:, title: "Contacts", outcome: "People write to us", tasks:).value
    # Tickets are opened one by one through the shared ticket service.
    allow_n_plus_one { Coworkers::Goals::Decide.call(account:, organization:, goal_id: goal.id, approve: true).value }
  end

  # Each command repeats every permission check on purpose.
  def request_mac(operation, values, status: :ok)
    allow_n_plus_one do
      post "/cli/v1/coworkers/macs/#{device.id}/#{operation}", params: { device_token: secret, **values }, headers:, as: :json
    end
    expect(response).to have_http_status(status)
    response.parsed_body["data"]
  end

  def turn(id = SecureRandom.uuid)
    request_mac(:turn, { attempt_id: id }).fetch("turn")&.merge("attempt_id" => id)
  end

  def answer(*commands, taken: turn)
    request_mac(:answer, { turn_id: taken.fetch("id"), attempt_id: taken.fetch("attempt_id"), reply: "Done.", commands: })["changes"]
  end

  def tasks = allow_n_plus_one { Coworkers::Task.order(:position).to_a }
  def code(task) = allow_n_plus_one { Ticketing::Ticket.find(task.ticket_id).code }
  def assign(task, role = "Teo") = { action: "assign_task", task: code(task), role:, reason: "Right skill" }
end

RSpec.shared_context "with a goal on a paired Mac" do
  include CoworkersGoalHelpers

  let(:organization) { create(:organization) }
  let(:account) { create(:membership, organization:, role: :owner).account }
  let(:project) { create(:project, organization:, key: "CLUB") }
  let(:team) { manage(:create, name: "Clubbel") }
  let(:secret) { SecureRandom.hex(32) }
  let!(:device) { Coworkers::MacPairing.new(account:, organization:, token: secret).pair(confirmed: true).value.device }
  let(:headers) do
    token = Accounts::ApiTokens::Issue.call(account:, organization:, name: "Mac lead").value.fetch(:secret)
    { "Authorization" => "Bearer #{token}" }
  end
  let!(:lead) do
    manage(:link, team_id: team.id, project_id: project.id)
    manage(:add_role, team_id: team.id, name: "Ada", instructions: "Lead the squad", project_ids: [ project.id ])
  end
  let!(:teo) do
    manage(:add_role, team_id: team.id, name: "Teo", instructions: "Write code", project_ids: [ project.id ]).tap do |puck|
      manage(:report_to, team_id: team.id, puck_id: puck.id, supervisor_id: lead.id, expected_version: team.reload.hierarchy_version)
    end
  end

  around do |example|
    previous = ENV["COWORKERS_ENABLED"]
    ENV["COWORKERS_ENABLED"] = "true"
    host! "127.0.0.1"
    example.run
  ensure
    ENV["COWORKERS_ENABLED"] = previous
  end

  before do
    create(:ticket_status, organization:, category: :open) if organization.ticket_statuses.none?
    create(:ticket_status, organization:, category: :done) if organization.ticket_statuses.category_done.none?
    create(:ticket_priority, organization:) if organization.ticket_priorities.none?
  end
end
