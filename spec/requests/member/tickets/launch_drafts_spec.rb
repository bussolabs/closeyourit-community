# frozen_string_literal: true

require "rails_helper"

RSpec.describe "Ticket launch drafts", type: :request do
  let(:organization) { create(:organization) }
  let(:project) { create(:project, organization:) }
  let!(:repository) { create(:github_repository, project:) }
  let(:editor) { create(:account).tap { |account| create(:membership, account:, organization:, role: :owner) } }
  let(:ticket) { create(:ticket, :agent_workable, organization:, project:, with_agent_workflow: true, description: "Check the invoice") }
  let(:workflow) { ticket.agent_workflow }
  let(:path) { member_ticket_launch_draft_path(ticket) }
  let(:queue) { Agents::TicketQueues::Candidates.new(project:, host: nil) }
  let(:host) do
    account = Accounts::Service::Create.call(organization:, name: "Worker", project_ids: [ project.id ]).value
    create(:agent_host, organization:, service_account: account, last_heartbeat_at: Time.current,
                        repositories: [ project.key ], runtimes: [ { "name" => "claude", "present" => true } ])
  end

  def sign_in(account)
    post login_path, params: { email: account.email, password: "Secret123!" }
  end

  def page
    get member_ticket_path(ticket)
    Nokogiri::HTML(response.body)
  end

  def start
    post path
    workflow.reload.launch_draft.fetch("revision")
  end

  def submit(revision, mode: "confirm", prompt: "Check totals")
    patch path, params: { mode:, revision:, prompt:, agent_eligibility: "allowed", phase: "closer_production" }
  end

  def candidate
    AgentTicketCandidateSerializer.new(ticket.reload).as_json.deep_stringify_keys.fetch("workflow")
  end

  def claim(run_id)
    Agents::TicketQueues::ClaimNext.call(organization:, project_key: project.key, host:, params: { host_id: host.id, run_id: })
  end

  before { sign_in(editor) }

  it "holds the ticket while editing, then passes just the confirmed note to one triage run" do
    ticket
    expect(queue.head_id).to eq(ticket.id)
    expect(page.at_css('[data-test="launch-draft-start"]')).to be_present
    revision = start
    expect(queue.head_id).to be_nil
    expect(queue.hold_reason(ticket.id)).to eq(:launch_draft)
    expect(claim("held").value).to be_nil
    expect(candidate).not_to have_key("confirmed_draft")
    expect(page.at_css('textarea[name="prompt"]').text).to include(ticket.title, ticket.description)

    submit(revision, mode: "save", prompt: "Recheck </textarea> first")
    saved = workflow.reload.launch_draft.fetch("revision")
    expect(saved).not_to eq(revision)
    expect(page.at_css('textarea[name="prompt"]').text.strip).to eq("Recheck </textarea> first")
    submit(revision)
    expect(queue.head_id).to be_nil

    submit(saved, prompt: "  Queue only this note  ")
    expect(queue.head_id).to eq(ticket.id)
    expect(candidate).to include("confirmed_draft" => "Queue only this note", "execution_phase" => "triage")
    submit(saved, prompt: "Replace the confirmed note")
    expect(candidate.fetch("confirmed_draft")).to eq("Queue only this note")
    expect { post path }.not_to change { workflow.reload.launch_draft }
    expect(Agents::Attempt).not_to exist
    result = claim("once")
    expect(result).to be_ok
    expect(AgentTicketCandidateSerializer.new(result.value.ticket).as_json.deep_stringify_keys.dig("workflow", "confirmed_draft")).to eq("Queue only this note")
    expect(claim("twice").value).to be_nil
    expect(workflow.reload.attempts.count).to eq(1)
    expect(candidate).not_to have_key("confirmed_draft")
  end

  it "rejects a preflight issued before the draft and prevents direct lease acquisition" do
    selection = Agents::TicketQueues::Selection.issue(ticket:, host:)
    start
    params = { host_id: host.id, run_id: "stale", ttl_seconds: Agents::PhaseProfile.fetch("triage").ttl }
    expect(Agents::TicketQueues::Claim.call(organization:, host:, selection_token: selection, params:)).to be_err
    result = Agents::Leases::Acquire.call(organization:, holder: Agents::Leases::Holder.host(host),
                                          ticket_reference: ticket.code, params: params.merge(ticket: ticket.code, execution_phase: "triage"))
    expect(result.error.code).to eq("launch_draft_pending")
    expect(Agents::Lease).not_to exist
  end

  it "requires a fresh preview after the ticket changes" do
    revision = start
    ticket.update!(title: "New scope")
    submit(revision)
    expect(flash[:alert]).to be_present
    expect(queue.head_id).to be_nil
    patch path, params: { mode: "refresh", revision: }
    expect(workflow.reload.launch_draft.fetch("revision")).to eq(revision)
    patch path, params: { mode: "refresh", revision:, confirm: 1 }
    fresh = workflow.reload.launch_draft
    expect(fresh.fetch("text")).to include("New scope")
    expect(fresh.fetch("revision")).not_to eq(revision)
    submit(fresh.fetch("revision"))
    expect(queue.head_id).to eq(ticket.id)
  end

  it "cannot be confirmed after a repository change" do
    revision = start
    repository.update!(default_branch: "other")
    submit(revision)
    expect(queue.head_id).to be_nil
    expect(candidate).not_to have_key("confirmed_draft")
  end

  it "never removes a safety stop or a human block" do
    revision = start
    Agents::Workflows::SafetyStop.call(workflow:, reason: "Hold", actor_name: "Worker")
    submit(revision)
    expect(workflow.reload.blocked_at).to be_present
    expect(workflow.launch_draft.fetch("revision")).to eq(revision)
    ticket.update!(agent_eligibility: :blocked)
    submit(revision)
    expect(ticket.reload).to be_agent_eligibility_blocked
    expect(page.at_css('[data-test="launch-draft-confirm"]')).to be_nil
  end

  it "does not create drafts on tickets outside the queue" do
    ticket.update!(agent_eligibility: :blocked)
    post path
    expect(workflow.reload.launch_draft).to be_nil
    expect(ticket.reload).to be_agent_eligibility_blocked
  end

  it "does not enable paused projects after confirmation" do
    revision = start
    project.update!(paused: true)
    submit(revision)
    expect(workflow.reload.launch_draft.fetch("revision")).to eq(revision)
    expect(candidate).not_to have_key("confirmed_draft")
  end

  { missing: nil, empty: " ", oversized: "🧱" * 4001, malformed: { text: "not a string" } }.each do |name, prompt|
    it "rejects a #{name} note" do
      submit(start, prompt:)
      expect(flash[:alert]).to be_present
      expect(queue.head_id).to be_nil
    end
  end

  it "truncates the preview without splitting a surrogate pair" do
    ticket.update!(title: "Test", description: "🚀" * 4_000)
    start
    expect(workflow.launch_draft.fetch("text")).to eq("Test\n\n" + "🚀" * 3_996 + "…")
  end

  it "counts browser line endings like the textarea at the UTF-16 limit" do
    submit(start, prompt: "a" * 7_998 + "\r\nb")
    expect(candidate.fetch("confirmed_draft")).to eq("a" * 7_998 + "\nb")
  end

  it "accepts a note exactly at the UTF-16 limit" do
    submit(start, prompt: "🧱" * 4000)
    expect(candidate.fetch("confirmed_draft")).to eq("🧱" * 4000)
  end

  it "does not expose the form or accept any edits from a reader" do
    revision = start
    reader = create(:account)
    create(:membership, account: reader, organization:, role: :member)
    create(:project_membership, account: reader, project:)
    sign_in(reader)
    expect(page.at_css('textarea[name="prompt"]')).to be_nil
    submit(revision, mode: "save")
    submit(revision)
    expect(workflow.reload.launch_draft.fetch("revision")).to eq(revision)
    expect(queue.head_id).to be_nil
  end

  it "hides tickets outside the organization" do
    foreign = create(:ticket, organization: create(:organization))
    post member_ticket_launch_draft_path(foreign)
    expect(response).to have_http_status(:not_found)
  end
end
