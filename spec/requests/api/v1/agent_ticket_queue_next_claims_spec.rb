# frozen_string_literal: true

require "rails_helper"

# CYRA-588 — presa in carico atomica dalla coda: un solo giro invece di preflight + claim. Additivo: il
# percorso in due passi resta identico e nessun client va aggiornato per forza.
RSpec.describe "Api::V1::AgentTicketQueueNextClaims (automator)", type: :request do
  let(:organization) { create(:organization) }
  let(:project) { create(:project, organization:, key: "CYRA") }
  let!(:repository) { create(:github_repository, project:) }
  let(:registration) do
    Agents::Hosts::Register.call(
      organization:, fingerprint: SecureRandom.hex(12), hostname: "runner-1", platform: "linux", arch: "amd64"
    ).value
  end
  let(:host) { registration.fetch(:host) }
  let(:headers) { { "Authorization" => "Bearer #{registration.fetch(:secret)}" } }
  let(:params) { { project_key: project.key, host_id: host.id, run_id: "run-42" } }
  let(:path) { "/api/v1/ticket_queue/next_claim" }

  before do
    host.update!(last_heartbeat_at: Time.current, certified_at: Time.current, repositories: [ project.key ], automator_version: "0.39.0",
                 runtimes: [ { "name" => "claude", "present" => true } ])
    create(:project_membership, account: host.service_account, project:)
  end

  it "delivers selected GitHub discussions in the same response as the claim" do
    ticket = create(:ticket, :agent_workable, organization:, project:, with_agent_workflow: true)
    workflow = pronta_per!(ticket.agent_workflow, :autopilot)
    selected = 10.times.map do |index|
      Agents::ReviewComment.create!(workflow:, repository_full_name: repository.full_name, pull_number: 7,
                                    thread_id: "PRRT_#{index}", path: "app/services/example.rb", line: index + 1,
                                    body: "Check <input> & fallback #{index}", outdated: index.even?)
    end
    earlier = create(:agent_attempt, organization:, workflow:, phase: "autopilot", status: "review_failed")
    Agents::ReviewComment.create!(workflow:, attempt: earlier, repository_full_name: repository.full_name,
                                  pull_number: 7, thread_id: "OLD", body: "Old comment")

    post path, params:, headers:, as: :json

    expect(response).to have_http_status(:created)
    data = response.parsed_body.fetch("data")
    rework = data.dig("candidate", "workflow", "rework")
    expect(rework.fetch("phase")).to eq("autopilot")
    expect(rework.fetch("findings").pluck("thread_id")).to match_array(selected.map(&:thread_id))
    expect(workflow.review_comments.pending.distinct.pluck(:received_by_id)).to eq([ data.fetch("attempt_id") ])
  end

  # La risposta è quella del claim in due passi — lease + attempt_id — con in più il candidato: chi salta
  # il preflight non l'ha mai visto e senza non avrebbe di che lavorare.
  it "consegna in una risposta sola il lease host-first e lo snapshot del candidato" do
    ticket = create(:ticket, :agent_workable, organization:, project:, with_agent_workflow: true)

    post path, params:, headers:, as: :json

    expect(response).to have_http_status(:created)
    data = response.parsed_body.fetch("data")
    expect(data).to include(
      "ticket" => ticket.code, "host_id" => host.id, "run_id" => "run-42", "agent" => nil,
      "execution_phase" => "triage", "review_depth" => "result"
    )
    expect(data.fetch("attempt_id")).to eq(Agents::Attempt.sole.id)
    expect(response.parsed_body.dig("data", "conversation_enabled")).to be(true)
    # CYRA-921: the machine learns with the work which engine reviews it.
    expect(data.fetch("review_mode")).to eq("cross")
    # CYAU-226: the reviewer by name; review_mode stays for automators that only know it.
    expect(data.fetch("reviewer")).to eq("codex")
    expect(data.fetch("work_engine")).to eq("claude")
    expect(data.fetch("candidate")).to include("code" => ticket.code, "id" => ticket.id)
    expect(data.dig("candidate", "workflow")).to include("execution_phase" => "triage")
    expect(Agents::Lease.sole).to have_attributes(ticket_id: ticket.id, authoritative_ttl_seconds: 3600)
  end

  # CYAU-227
  it "uses the organization's engines for a machine without a choice of its own" do
    create(:agent_automator_setting, organization:, work_engine: "codex", reviewer: "codex")
    host.update!(runtimes: [ { "name" => "codex", "present" => true } ])
    create(:ticket, :agent_workable, organization:, project:, with_agent_workflow: true)

    post path, params:, headers:, as: :json

    expect(response).to have_http_status(:created)
    expect(response.parsed_body.fetch("data")).to include("work_engine" => "codex", "reviewer" => "codex", "review_mode" => "same")
    expect(Agents::Attempt.sole).to have_attributes(runtime: "codex", expected_reviewer: "codex")
  end

  # CYAU-228
  it "names the OpenRouter model when OpenCode reviews" do
    create(:agent_automator_setting, organization:, reviewer: "opencode", opencode_model: "anthropic/claude-sonnet-4.5")
    create(:agent_openrouter_credential, organization:)
    host.update!(runtimes: host.runtimes + [ { "name" => "opencode", "present" => true } ])
    create(:ticket, :agent_workable, organization:, project:, with_agent_workflow: true)

    post path, params:, headers:, as: :json

    expect(response).to have_http_status(:created)
    expect(response.parsed_body.fetch("data")).to include("reviewer" => "opencode", "reviewer_model" => "anthropic/claude-sonnet-4.5")

    # The model is fixed with the work: a later change on the Automator page does not reach this attempt.
    Agents::AutomatorSetting.for(organization).update!(opencode_model: "openai/gpt-oss-20b")
    expect(Agents::Attempt.sole.reload.reviewer_model).to eq("anthropic/claude-sonnet-4.5")
  end

  # CYRA-1409 — the third engine that settles a disagreement is OpenCode, whoever reviews.
  it "names the OpenCode model even when Claude or Codex reviews" do
    create(:agent_automator_setting, organization:, reviewer: "codex", opencode_model: "anthropic/claude-sonnet-4.5")
    create(:ticket, :agent_workable, organization:, project:, with_agent_workflow: true)

    post path, params:, headers:, as: :json

    expect(response.parsed_body.fetch("data")).to include("reviewer" => "codex", "reviewer_model" => "anthropic/claude-sonnet-4.5")
  end

  # CYAU-329
  it "tells the machine the project's choice for the Tester" do
    create(:ticket, :agent_workable, organization:, project:, with_agent_workflow: true)
    project.update!(tester: "dry_run")

    post path, params:, headers:, as: :json

    expect(response.parsed_body.fetch("data")).to include("tester" => "dry_run")
  end

  # CYRA-1449
  it "tells the machine whether the project releases without an AI session" do
    create(:ticket, :agent_workable, organization:, project:, with_agent_workflow: true)

    post path, params:, headers:, as: :json
    expect(response.parsed_body.fetch("data")).to include("scripted_release" => false)
  end

  it "tells the machine to run the release script when the project switched it on" do
    create(:ticket, :agent_workable, organization:, project:, with_agent_workflow: true)
    project.update!(scripted_release: true)

    post path, params:, headers:, as: :json
    expect(response.parsed_body.fetch("data")).to include("scripted_release" => true)
  end

  # CYRA-1133
  it "uses the engine and model the council chose for the ticket" do
    host.update!(runtimes: [ { "name" => "claude", "present" => true }, { "name" => "codex", "present" => true } ])
    ticket = create(:ticket, :agent_workable, organization:, project:, with_agent_workflow: true)
    create(:agent_council_proposal, ticket:, outcome: "ticket", suggested_engine: "codex", suggested_model: "gpt-6-astra")

    post path, params:, headers:, as: :json

    expect(response).to have_http_status(:created)
    expect(response.parsed_body.fetch("data")).to include("work_engine" => "codex", "work_model" => "gpt-6-astra", "reviewer" => "claude")
    expect(Agents::Attempt.sole).to have_attributes(runtime: "codex", work_model: "gpt-6-astra", expected_reviewer: "claude")
  end

  # CYAU-300
  it "gives a code conflict waiting for its resolution to Codex, reviewed by Claude, and says so" do
    host.update!(runtimes: [ { "name" => "claude", "present" => true }, { "name" => "codex", "present" => true } ])
    ticket = create(:ticket, :agent_workable, organization:, project:, with_agent_workflow: true)
    pronta_per!(ticket.agent_workflow, "autopilot")
    ticket.agent_workflow.update!(conflict_resolution_requested_at: 1.minute.ago)

    post path, params:, headers:, as: :json

    expect(response).to have_http_status(:created)
    data = response.parsed_body.fetch("data")
    expect(data).to include("work_engine" => "codex", "reviewer" => "claude")
    expect(data.dig("candidate", "workflow", "conflict_resolution")).to be(true)
  end

  # Seen on AAC-13: the mark outlived its round, and a planning session was told to resolve a conflict it cannot touch.
  it "does not carry the conflict resolution into a phase other than the work" do
    host.update!(runtimes: [ { "name" => "claude", "present" => true }, { "name" => "codex", "present" => true } ])
    ticket = create(:ticket, :agent_workable, organization:, project:, with_agent_workflow: true)
    pronta_per!(ticket.agent_workflow, "planner")
    ticket.agent_workflow.update!(conflict_resolution_requested_at: 1.minute.ago)

    post path, params:, headers:, as: :json

    expect(response).to have_http_status(:created)
    data = response.parsed_body.fetch("data")
    expect(data.fetch("work_engine")).to eq("claude")
    expect(data.dig("candidate", "workflow", "conflict_resolution")).to be(false)
  end

  it "keeps the machine's engine for a resolution when the machine has no Codex" do
    ticket = create(:ticket, :agent_workable, organization:, project:, with_agent_workflow: true)
    pronta_per!(ticket.agent_workflow, "autopilot")
    ticket.agent_workflow.update!(conflict_resolution_requested_at: 1.minute.ago)

    post path, params:, headers:, as: :json

    expect(response.parsed_body.dig("data", "work_engine")).to eq("claude")
    expect(response.parsed_body.dig("data", "candidate", "workflow", "conflict_resolution")).to be(true)
  end

  # CYRA-921
  it "records the work under the engine the machine was told to use" do
    host.update!(work_engine: "codex", runtimes: [ { "name" => "codex", "present" => true } ])
    create(:ticket, :agent_workable, organization:, project:, with_agent_workflow: true)

    post path, params:, headers:, as: :json

    expect(response).to have_http_status(:created)
    expect(response.parsed_body.dig("data", "work_engine")).to eq("codex")
    expect(response.parsed_body.dig("data", "reviewer")).to eq("claude")
    expect(response.parsed_body.dig("data", "review_mode")).to eq("cross")
    expect(Agents::Attempt.sole.runtime).to eq("codex")
  end

  # CYRA-1443 — OpenCode works on the machine's own model: no OpenRouter model travels with the work.
  it "gives the work to OpenCode on a machine set to work with it" do
    host.update!(work_engine: "opencode", runtimes: [ { "name" => "opencode", "present" => true } ])
    create(:ticket, :agent_workable, organization:, project:, with_agent_workflow: true)

    post path, params:, headers:, as: :json

    expect(response).to have_http_status(:created)
    expect(response.parsed_body.fetch("data")).to include("work_engine" => "opencode", "reviewer" => "codex")
    expect(Agents::Attempt.sole).to have_attributes(runtime: "opencode", work_model: nil)
  end

  it "keeps work away from a machine set to OpenCode that does not have it" do
    host.update!(work_engine: "opencode")
    create(:ticket, :agent_workable, organization:, project:, with_agent_workflow: true)

    post path, params:, headers:, as: :json

    expect(Agents::Attempt.count).to eq(0)
  end

  it "risponde «niente lavoro» quando la coda è vuota" do
    post path, params:, headers:, as: :json

    expect(response).to have_http_status(:ok)
    expect(response.parsed_body).to eq({ "data" => nil })
    expect(Agents::Lease).not_to exist
  end

  it "non consegna lo stesso ticket a due postazioni" do
    ticket = create(:ticket, :agent_workable, organization:, project:, with_agent_workflow: true)
    other = Agents::Hosts::Register.call(
      organization:, fingerprint: SecureRandom.hex(12), hostname: "runner-2", platform: "linux", arch: "amd64"
    ).value
    other_host = other.fetch(:host)
    other_host.update!(last_heartbeat_at: Time.current, certified_at: Time.current, repositories: [ project.key ], automator_version: "0.39.0",
                       runtimes: [ { "name" => "claude", "present" => true } ])
    create(:project_membership, account: other_host.service_account, project:)

    post path, params:, headers:, as: :json
    expect(response).to have_http_status(:created)

    post path, params: params.merge(host_id: other_host.id, run_id: "run-43"),
         headers: { "Authorization" => "Bearer #{other.fetch(:secret)}" }, as: :json

    expect(response).to have_http_status(:ok)
    expect(response.parsed_body).to eq({ "data" => nil })
    expect(Agents::Lease.where(ticket:).count).to eq(1)
  end

  it "rifiuta un bearer mancante o non valido" do
    create(:ticket, :agent_workable, organization:, project:, with_agent_workflow: true)

    post path, params:, headers: { "Authorization" => "Bearer cyi_ah_inesistente" }, as: :json

    expect(response).to have_http_status(:unauthorized)
    expect(response.parsed_body.dig("error", "code")).to eq("R401-AGENT-001")
    expect(Agents::Lease).not_to exist
  end

  it "rifiuta un host_id diverso dall'identità del bearer" do
    create(:ticket, :agent_workable, organization:, project:, with_agent_workflow: true)
    other_host = create(:agent_host, organization:)

    post path, params: params.merge(host_id: other_host.id), headers:, as: :json

    expect(response).to have_http_status(:forbidden)
    expect(response.parsed_body.dig("error", "code")).to eq("R403-LEASE-001")
    expect(Agents::Lease).not_to exist
  end

  it "non rivela un progetto fuori dallo scope dell'host" do
    other_project = create(:project, organization:, key: "OTHR")
    create(:github_repository, project: other_project, installation: repository.installation)
    create(:ticket, :agent_workable, organization:, project: other_project, with_agent_workflow: true)

    post path, params: params.merge(project_key: other_project.key), headers:, as: :json

    expect(response).to have_http_status(:not_found)
    expect(response.parsed_body.dig("error", "code")).to eq("R404-AGENT-002")
    expect(Agents::Lease).not_to exist
  end

  it "riporta il tetto dei limiti con lo stesso codice del percorso in due passi" do
    create(:agent_limit_policy, organization:, max_parallel: 0)
    create(:ticket, :agent_workable, organization:, project:, with_agent_workflow: true)

    post path, params:, headers:, as: :json

    expect(response).to have_http_status(:conflict)
    expect(response.parsed_body.fetch("error")).to include(
      "code" => "R409-QUEUE-002", "details" => { "reason" => "max_parallel" }
    )
    expect(Agents::Lease).not_to exist
  end

  # Scenario 4 del ticket: l'aggiunta è additiva. La sequenza di oggi — preflight firmato, poi claim —
  # continua a funzionare accanto al percorso nuovo, sullo stesso progetto e con lo stesso host.
  it "lascia intatto il percorso in due passi" do
    create(:ticket, :agent_workable, organization:, project:, with_agent_workflow: true)

    get "/api/v1/ticket_queue", params: { project_key: project.key }, headers: headers
    expect(response).to have_http_status(:ok)
    candidate = response.parsed_body.fetch("data")

    post "/api/v1/ticket_queue/claims",
         params: { selection_token: candidate.fetch("selection_token"), host_id: host.id,
                   run_id: "two-step", ttl_seconds: 3600 },
         headers:, as: :json

    expect(response).to have_http_status(:created)
    expect(response.parsed_body.dig("data", "ticket")).to eq(candidate.fetch("code"))
    expect(Agents::Lease.sole.run_id).to eq("two-step")
  end
end
