# frozen_string_literal: true

require "rails_helper"

RSpec.describe "CLI coworker assignments", type: :request do
  include SystemWaitHelpers

  let(:organization) { create(:organization) }
  let(:account) { create(:account).tap { |a| create(:membership, organization:, account: a, role: :owner) } }
  let(:project) { create(:project, organization:) }
  let!(:ticket) { create(:ticket, :agent_workable, organization:, project:, with_agent_workflow: true) }
  let(:puck) { Coworkers::Puck.create!(organization:, account:, name: "Review", instructions: "Inspect") }
  let(:run) do
    puck.runs.create!(kind: "chat", status: "completed", input: "Conversation outside the assignment", account:,
                      scope: Coworkers::Scope.capture(account:, organization:, puck:))
  end
  let(:proposal) do
    payload = { ticket_id: ticket.id, project_id: project.id, destination: "puckies", execution_version: 0,
                expires_at: 2.days.from_now.iso8601 }
    run.action_proposals.create!(organization:, account:, kind: :start_agent_work, payload:)
  end
  let(:headers) { headers_for(account) }
  let(:path) { "/cli/v1/coworkers/#{puck.id}/assignments" }
  let(:record) { Coworkers::Assignment.find_by!(proposal_id: proposal.id) }
  let(:member_path) { "#{path}/#{record.id}" }

  around do |example|
    previous = ENV["COWORKERS_ENABLED"]
    ENV["COWORKERS_ENABLED"] = "true"
    host! "127.0.0.1"
    example.run
  ensure
    ENV["COWORKERS_ENABLED"] = previous
  end

  def headers_for(actor)
    result = Accounts::ApiTokens::Issue.call(account: actor, organization:, name: "Test")
    { "Authorization" => "Bearer #{result.value.fetch(:secret)}" }
  end

  def confirm
    expect(Assistant::Proposals::Confirm.call(proposal:, account:, organization:)).to be_ok
  end

  context "with a team role" do
    def manage(action, **options)
      outcome = Coworkers::Teams::Manage.call(organization:, account:, action:, **options)
      raise outcome.error if outcome.err?

      outcome.value
    end

    let(:team) { manage(:create, name: "Team") }
    let(:puck) do
      role = manage(:add_role, team_id: team.id, name: "Reader", instructions: "Review")
      manage(:link, team_id: team.id, project_id: project.id)
      manage(:grant, team_id: team.id, project_id: project.id, puck_id: role.id)
      role
    end
    let(:run) do
      mandate = { "listed" => true, "project_ids" => [ project.id ] }
      scope = Coworkers::Scope.capture(account:, organization:, puck:, project_id: project.id, mandate:)
      puck.runs.create!(kind: "chat", status: "completed", input: "Review", account:, scope:)
    end

    it "declines new role delegations before approval until delegated assignments are supported" do
      scope = Coworkers::Scope.capture(account:, organization:, puck:, parent: run, project_id: project.id,
                                       mandate: { "listed" => true, "project_ids" => [ project.id ] })
      child = puck.runs.create!(kind: "task", status: "completed", input: "Review", account:, scope:, parent_run: run)
      request = child.action_proposals.create!(organization:, account:, kind: :start_agent_work, payload: proposal.payload)
      expect(Assistant::Proposals::Confirm.call(proposal: request, account:, organization:)).to be_err
      expect(ticket.reload.execution_destination).to eq("legacy")
      get path, headers:, as: :json
      expect(response.parsed_body.fetch("data")).to eq([])
    end

    it "paginates only permitted versions in one batch per page" do
      # Fixture creation invokes the same approval path repeatedly. The first page is checked for N+1 queries.
      allow_n_plus_one do
        21.times do |version|
          decision = run.action_proposals.create!(organization:, account:, kind: :start_agent_work,
                                                  payload: proposal.payload.merge("execution_version" => version))
          expect(Assistant::Proposals::Confirm.call(proposal: decision, account:, organization:)).to be_ok
        end
      end
      get path, headers:, as: :json
      expect(response).to have_http_status(:ok)
      expect(response.parsed_body.fetch("data").pluck("version")).to eq(21.downto(2).to_a)
      expect(response.parsed_body.fetch("meta")).to eq("page" => 1, "more" => true)
      # Same access checks as the first page, with a different offset.
      allow_n_plus_one { get path, headers:, params: { page: 2 }, as: :json }
      expect(response.parsed_body.fetch("data").sole.fetch("version")).to eq(1)
      expect(response.parsed_body.fetch("meta")).to eq("page" => 2, "more" => false)
    end

    it "allows the requester to read and cancel this role's current assignment only" do
      confirm
      get path, headers:, as: :json
      expect(response).to have_http_status(:ok)
      expect(response.parsed_body.fetch("data").sole.fetch("id")).to eq(record.id)
      post "#{member_path}/cancel", headers:, as: :json
      expect(response).to have_http_status(:ok)
      expect(record.reload.status).to eq("cancelled")
    end

    it "does not revive a former mandate when a project is linked again" do
      confirm
      manage(:unlink, team_id: team.id, project_id: project.id)
      manage(:link, team_id: team.id, project_id: project.id)
      manage(:grant, team_id: team.id, project_id: project.id, puck_id: puck.id)
      get path, headers:, as: :json
      expect(response).to have_http_status(:ok)
      expect(response.parsed_body.fetch("data")).to eq([])
      post "#{member_path}/cancel", headers:, as: :json
      expect(response).to have_http_status(:not_found)
      expect(Assistant::Proposals::Confirm.call(proposal:, account:, organization:)).to be_err
      expect(Coworkers::Assignments::Claim.call(organization:, account:, ticket_id: ticket.id, proposal_id: proposal.id,
                                                version: 1, attempt_id: SecureRandom.uuid)).to be_err
      expect(record.reload.events.count).to eq(1)
    end

    it "blocks access to the earlier version after a role is re-enabled" do
      confirm
      manage(:disable, team_id: team.id, puck_id: puck.id)
      manage(:enable, team_id: team.id, puck_id: puck.id)
      get member_path, headers:, as: :json
      expect(response).to have_http_status(:not_found)
    end
  end

  it "shows a blocked explanation and still permits withdrawal after the mandate expires" do
    deadline = Agents::Leases::Clock.current + 1.second
    proposal.update!(payload: proposal.payload.merge("expires_at" => deadline.iso8601(6)))
    confirm
    # This poll is test setup. Both requests below keep query detection enabled.
    allow_n_plus_one do
      wait_until("PostgreSQL deadline", timeout: 5) { Agents::Leases::Clock.current >= deadline }
    end
    get member_path, headers:, as: :json
    expect(response.parsed_body.dig("data", "reason")).to eq("mandate_expired")
    post "#{member_path}/cancel", headers:, as: :json
    expect(response).to have_http_status(:ok)
  end

  it "lists several versions once in descending order and excludes other Puckies" do
    confirm
    next_proposal = run.action_proposals.create!(organization:, account:, kind: :start_agent_work,
                                                payload: proposal.payload.merge("execution_version" => 1))
    expect(Assistant::Proposals::Confirm.call(proposal: next_proposal, account:, organization:)).to be_ok
    get path, headers:, as: :json
    expect(response.parsed_body.fetch("data").pluck("status")).to eq(%w[waiting superseded])
    expect(response.parsed_body.fetch("meta")).to eq("page" => 1, "more" => false)
  end

  it "shows the actual resource constraint instead of reporting an absent Mac" do
    confirm
    Coworkers::Budget.create!(organization:, monthly_token_cap: 10)
    get path, headers:, as: :json
    expect(response.parsed_body.fetch("data").sole.fetch("reason")).to eq("budget_exhausted")
  end

  it "does not serve records from a removed source conversation" do
    confirm
    current = record
    # Removing a run checks both Active Storage attachments during setup.
    allow_n_plus_one { run.destroy! }
    get member_path, headers:, as: :json
    expect(response).to have_http_status(:not_found)
    expect(current.events.count).to eq(1)
  end

  it "shows a missing grant without disclosing the conversation" do
    confirm
    proposal.destroy!
    get member_path, headers:, as: :json
    expect(response.parsed_body.dig("data", "reason")).to eq("grant_unavailable")
    expect(response.body).not_to include(run.input)
  end

  it "keeps a local Mac preview pending when a legacy client offers a generic yes" do
    receipt = Coworkers::Assignments::Prepare.call(organization:, account:, run_id: run.id, ticket_id: ticket.id).value
    id = receipt.fetch("proposal_id")
    post "/cli/v1/coworkers/#{puck.id}/proposals/#{id}/confirm", headers:, params: { receipt: }, as: :json
    expect(response).to have_http_status(:conflict)
    expect(Assistant::Proposal.find(id)).to be_status_pending
    expect(ticket.reload.execution_version).to eq(0)
  end

  it "rejects a public host and a non-local caller before exposing assignments" do
    confirm
    host! "www.example.com"
    get path, headers:, as: :json
    expect(response).to have_http_status(:not_found)
    host! "127.0.0.1"
    post "#{member_path}/cancel", headers: headers.merge("REMOTE_ADDR" => "192.0.2.1"), as: :json
    expect(response).to have_http_status(:not_found)
    expect(record.reload.status).to eq("waiting")
  end

  it "shows a recent contact only as a wait for dispatch and never creates an attempt" do
    confirm
    pairing = Coworkers::MacPairing.new(account:, organization:, token: SecureRandom.hex(32))
    device = pairing.pair(confirmed: true).value.device
    get path, headers:, as: :json
    expect(response.parsed_body.fetch("data").sole.fetch("reason")).to eq("waiting_for_dispatch")
    expect(response.body).not_to include(device.id)
    expect(ticket.reload.execution_claim_id).to be_nil
    expect(record.events.pluck(:kind)).to eq([ "approved" ])
  end

  it "ignores a Mac paired by a different account in the same organization" do
    confirm
    Connections::Membership.find_by!(organization:, account:).update!(role: :admin)
    create(:project_membership, account:, project:)
    other = create(:membership, organization:, role: :owner).account
    paired = Coworkers::MacPairing.new(account: other, organization:, token: SecureRandom.hex(32)).pair(confirmed: true)
    expect(paired).to be_ok
    get path, headers:, as: :json
    expect(response.parsed_body.fetch("data").sole.fetch("reason")).to eq("mac_unavailable")
    expect(response.body).not_to include(paired.value.device.id)
  end

  it "does not trust stale contact from a paired Mac" do
    confirm
    pairing = Coworkers::MacPairing.new(account:, organization:, token: SecureRandom.hex(32))
    device = pairing.pair(confirmed: true).value.device
    device.update!(last_seen_at: 1.minute.ago)
    get path, headers:, as: :json
    expect(response.parsed_body.fetch("data").sole.fetch("reason")).to eq("mac_unavailable")
  end

  it "returns 401 without authentication and 404 when the feature is unavailable" do
    get path, as: :json
    expect(response).to have_http_status(:unauthorized)
    ENV["COWORKERS_ENABLED"] = "false"
    get path, headers:, as: :json
    expect(response).to have_http_status(:not_found)
  end

  it "returns an empty list until a decision is approved" do
    get path, headers:, as: :json
    expect(response).to have_http_status(:ok)
    expect(response.parsed_body.fetch("data")).to eq([])
  end

  it "lists one assignment after repeated confirmations and does not expose the conversation" do
    post "/cli/v1/coworkers/#{puck.id}/proposals/#{proposal.id}/confirm", headers:, as: :json
    expect(response).to have_http_status(:ok)
    # Repeat only the same request outside query detection. The list below remains checked.
    allow_n_plus_one do
      post "/cli/v1/coworkers/#{puck.id}/proposals/#{proposal.id}/confirm", headers:, as: :json
      expect(response).to have_http_status(:ok)
    end
    get path, headers:, as: :json
    expect(response).to have_http_status(:ok)
    item = response.parsed_body.fetch("data").sole
    expect(item).to include("id" => record.id, "status" => "waiting", "reason" => "mac_unavailable",
                            "ticket_id" => ticket.id, "objective" => ticket.title)
    expect(response.body).not_to include(run.input)
  end

  it "exposes ordered history and idempotent cancellation without starting the Mac" do
    confirm
    post "#{member_path}/cancel", headers:, as: :json
    expect(response).to have_http_status(:ok)
    # A redelivery repeats authentication and the very same assignment lookup.
    allow_n_plus_one do
      post "#{member_path}/cancel", headers:, as: :json
      expect(response).to have_http_status(:ok)
      expect(response.parsed_body.dig("data", "status")).to eq("cancelled")
    end
    get member_path, headers:, as: :json
    expect(response).to have_http_status(:ok)
    events = response.parsed_body.dig("data", "events")
    expect(events.pluck("kind")).to eq(%w[approved cancelled])
    expect(events.pluck("position")).to eq([ 1, 2 ])
    expect(ticket.reload.execution_claim_id).to be_nil
  end

  it "refuses cancellation after a reservation and distinguishes the attempt in history" do
    confirm
    attempt = SecureRandom.uuid
    expect(Coworkers::Assignments::Claim.call(organization:, account:, ticket_id: ticket.id, proposal_id: proposal.id,
                                              version: 1, attempt_id: attempt)).to be_ok
    post "#{member_path}/cancel", headers:, as: :json
    expect(response).to have_http_status(:conflict)
    get member_path, headers:, as: :json
    expect(response.parsed_body.dig("data", "events").last).to include("attempt_id" => attempt, "kind" => "reserved")
    expect(record.reload.status).to eq("reserved")
  end

  it "hides another requester's work even when both accounts can see the same Puck" do
    puck.update!(visibility: "team", project:)
    confirm
    other = create(:account)
    create(:membership, account: other, organization:, role: :member)
    create(:project_membership, account: other, project:)
    theirs = headers_for(other)
    get path, headers: theirs, as: :json
    expect(response.parsed_body.fetch("data")).to eq([])
    get member_path, headers: theirs, as: :json
    expect(response).to have_http_status(:not_found)
    post "#{member_path}/cancel", headers: theirs, as: :json
    expect(response).to have_http_status(:not_found)
    expect(record.reload.status).to eq("waiting")
  end

  it "hides an assignment on scope withdrawal or through another Puck" do
    confirm
    another = Coworkers::Puck.create!(organization:, account:, name: "Other", instructions: "Inspect")
    get "/cli/v1/coworkers/#{another.id}/assignments/#{record.id}", headers:, as: :json
    expect(response).to have_http_status(:not_found)
    run.update!(scope: run.scope.merge("project_ids" => []))
    get path, headers:, as: :json
    expect(response.parsed_body.fetch("data")).to eq([])
    post "#{member_path}/cancel", headers:, as: :json
    expect(response).to have_http_status(:not_found)
    expect(record.reload.status).to eq("waiting")
  end
end
