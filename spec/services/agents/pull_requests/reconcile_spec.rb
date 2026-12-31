# frozen_string_literal: true

require "rails_helper"

RSpec.describe Agents::PullRequests::Reconcile do
  let(:ticket) { create(:ticket, with_agent_workflow: true) }
  let(:workflow) { ticket.agent_workflow }
  let(:repository) { create(:github_repository, project: ticket.project) }
  let(:candidate) { create(:agent_delivery_candidate, workflow:, repository:, repository_full_name: repository.full_name) }
  let!(:operation) { Agents::PullRequestOperation.record!(candidate) }
  let(:client) { instance_double(Github::Client) }
  let(:coordinates) { [ repository.github_installation_id, repository.full_name, candidate.number ] }
  let(:closed_at) { Time.current.iso8601 }
  let(:remote) do
    { "title" => "Agent work", "html_url" => "https://github.com/#{repository.full_name}/pull/#{candidate.number}",
      "state" => "open", "merged" => false, "created_at" => workflow.created_at.iso8601,
      "user" => { "login" => "automation[bot]", "type" => "Bot" },
      "head" => { "ref" => "ticket/#{ticket.code}", "repo" => { "full_name" => repository.full_name } } }
  end
  let(:transition) do
    { "id" => 123, "event" => "closed", "created_at" => closed_at, "actor" => { "login" => "automation[bot]" } }
  end

  before do
    allow(client).to receive(:pull_request).with(*coordinates).and_return(remote)
    allow(client).to receive(:app_bot_login).and_return("automation[bot]")
    allow(client).to receive(:comment_pull_request_once)
    allow(client).to receive(:pull_request_last_transition).and_return(transition)
    allow(client).to receive(:update_pull_request_state) do |*_, state:|
      remote.merge!("state" => state, "closed_at" => state == "closed" ? closed_at : nil)
    end
    allow(client).to receive(:ref)
  end

  def reconcile
    described_class.call(record: operation.reload, client:)
  end

  def cancel
    Agents::Workflows::Cancel.call(workflow:, actor: nil, by_server: true, reason: "Stop")
  end

  def restart
    Agents::Workflows::Restart.call(workflow:, actor: nil, by_server: true)
  end

  it "closes with an operation-specific comment, keeps the branch, and reopens the same proposal" do
    cancel
    reconcile
    expect(client).to have_received(:comment_pull_request_once).with(*coordinates,
      marker: "<!-- cyra-operation:#{operation.operation_key} -->", body: include("branch is preserved"))
    expect(operation.reload).to have_attributes(pending: false, closed_event_id: 123)
    expect(ticket.github_pull_requests.pluck(:number)).to eq([ candidate.number ])

    expect(restart).to be_ok
    expect(Agents::DeliveryCandidate.exists?(candidate.id)).to be false
    reconcile
    expect(client).to have_received(:ref).with(*coordinates.first(2), "heads/ticket/#{ticket.code}")
    expect(client).to have_received(:update_pull_request_state).with(*coordinates, state: "open")
    expect(ticket.reload.agent_workflow.autopilot_approved_at).to be_nil
    expect(ticket.agent_workflow.review_candidate_id).to be_nil
  end

  {
    "comes from another repository" => [ ->(pull) { pull["head"]["repo"]["full_name"] = "other/fork" }, "unverified_provenance" ],
    "has an unreadable date" => [ ->(pull) { pull["created_at"] = "2026-99-99" }, "unverified_provenance" ]
  }.each do |state, (change, error)|
    it "leaves a proposal untouched when it #{state}" do
      cancel
      change.call(remote)
      reconcile
      expect(client).not_to have_received(:update_pull_request_state)
      expect(operation.reload).to have_attributes(pending: false, last_error: error)
    end
  end

  it "stops when the proposal changes during the comment" do
    cancel
    allow(client).to receive(:comment_pull_request_once) { remote["state"] = "closed" }
    reconcile
    expect(client).not_to have_received(:update_pull_request_state)
    expect(operation.reload.last_error).to eq("remote_state_changed")
  end

  it "stops when a person reopens it or its origin changes during the comment" do
    cancel
    allow(client).to receive(:comment_pull_request_once) { transition.merge!("event" => "reopened", "actor" => { "login" => "person" }) }
    reconcile
    expect(operation.reload.last_error).to eq("human_reopened")
    expect(client).not_to have_received(:update_pull_request_state)
  end

  it "does not claim a closure without a matching receipt or act without the app identity" do
    cancel
    transition["created_at"] = 1.hour.ago.iso8601
    reconcile
    expect(operation.reload).to have_attributes(last_error: "closure_receipt_missing", closed_event_id: nil)
    operation.update!(pending: true)
    remote["state"] = "open"
    allow(client).to receive(:app_bot_login).and_return(nil)
    reconcile
    expect(operation.reload.last_error).to eq("unverified_provenance")
  end

  it "does not repeat a completed close" do
    cancel
    reconcile
    reconcile
    expect(client).to have_received(:update_pull_request_state).once
    expect(client).to have_received(:comment_pull_request_once).once
  end

  it "keeps an open proposal when restart supersedes a queued close" do
    cancel
    restart
    reconcile
    expect(client).not_to have_received(:update_pull_request_state)
    expect(operation.reload.pending).to be false
  end

  it "reconciles the newest intent when restart happens during the remote close" do
    cancel
    allow(client).to receive(:update_pull_request_state).with(*coordinates, state: "closed") do
      restart
      remote.merge!("state" => "closed", "closed_at" => closed_at)
    end
    reconcile
    expect(operation.reload.pending).to be true
    reconcile
    expect(client).to have_received(:update_pull_request_state).with(*coordinates, state: "open")
  end

  it "does not close after restart during the comment request" do
    cancel
    allow(client).to receive(:comment_pull_request_once) { restart }
    reconcile
    expect(client).not_to have_received(:update_pull_request_state)
    expect(operation.reload.pending).to be true
  end

  it "closes a proposal for a run set aside without cancellation and reopens it after restart" do
    workflow.update!(blocked_at: Time.current, blocked_kind: "attempt_limit", blocked_phase: "autopilot",
                     blocked_reason: "Retries exhausted", set_aside_at: Time.current)
    reconcile
    expect(client).to have_received(:update_pull_request_state).with(*coordinates, state: "closed")
    restart
    reconcile
    expect(client).to have_received(:update_pull_request_state).with(*coordinates, state: "open")
  end

  it "does not close a proposal reopened by a person" do
    cancel
    transition.merge!("event" => "reopened", "actor" => { "login" => "person" })
    reconcile
    expect(client).not_to have_received(:comment_pull_request_once)
    expect(client).not_to have_received(:update_pull_request_state)
  end

  it "leaves merged proposals untouched" do
    cancel
    remote.merge!("state" => "closed", "merged" => true)
    reconcile
    expect(client).not_to have_received(:update_pull_request_state)
    expect(client).not_to have_received(:comment_pull_request_once)
    expect(operation.reload.last_error).to eq("merged")
  end

  it "leaves a human author untouched even when the delivery names the proposal" do
    cancel
    remote["user"] = { "login" => "person", "type" => "User" }
    reconcile
    expect(client).not_to have_received(:update_pull_request_state)
    expect(operation.reload.last_error).to eq("unverified_provenance")
  end

  it "leaves a proposal opened by a person through the app untouched" do
    create(:github_pull_request, repository:, ticket:, number: candidate.number, human_created: true)
    cancel
    reconcile
    expect(client).not_to have_received(:update_pull_request_state)
  end

  it "rejects a proposal predating the originating workflow" do
    cancel
    remote["created_at"] = 1.day.ago.iso8601
    reconcile
    expect(operation.reload.last_error).to eq("unverified_provenance")
    expect(client).not_to have_received(:update_pull_request_state)
  end

  it "does not reopen a proposal whose closure is unknown" do
    remote.merge!("state" => "closed", "closed_at" => closed_at)
    restart
    reconcile
    expect(operation.reload.last_error).to eq("closure_not_verified")
    expect(client).not_to have_received(:update_pull_request_state)
  end

  it "does not reopen a proposal closed again by a person" do
    cancel
    reconcile
    restart
    transition.merge!("id" => 456, "actor" => { "login" => "person" })
    reconcile
    expect(operation.reload.last_error).to eq("closure_not_verified")
    expect(client).not_to have_received(:update_pull_request_state).with(*coordinates, state: "open")
  end

  it "does not reopen when the head branch was removed externally" do
    cancel
    reconcile
    restart
    allow(client).to receive(:ref).and_raise(Github::Client::Error.new("Missing", code: "R404-GITHUB-010", status: :not_found))
    reconcile
    expect(operation.reload).to have_attributes(last_error: "R404-GITHUB-010", pending: false)
    expect(client).not_to have_received(:update_pull_request_state).with(*coordinates, state: "open")
  end

  it "records a missing proposal without undoing cancellation" do
    cancel
    allow(client).to receive(:pull_request).and_raise(Github::Client::Error.new("Missing", code: "R404-GITHUB-010", status: :not_found))
    reconcile
    expect(operation.reload).to have_attributes(last_error: "R404-GITHUB-010", pending: false)
    expect(workflow.reload.cancelled_at).to be_present
  end

  it "records a definitive rejection without retrying it" do
    cancel
    allow(client).to receive(:update_pull_request_state)
      .and_raise(Github::Client::Error.new("Rejected", code: "R502-GITHUB-001", http_status: 422))
    reconcile
    expect(operation.reload).to have_attributes(last_error: "R502-GITHUB-001", pending: false)
  end

  it "does not close a proposal merged while the comment was being posted" do
    cancel
    allow(client).to receive(:comment_pull_request_once) { remote.merge!("state" => "closed", "merged" => true) }
    reconcile
    expect(client).not_to have_received(:update_pull_request_state)
  end

  it "does not claim an ambiguous close as its own" do
    cancel
    transition["actor"] = { "login" => "person" }
    reconcile
    expect(operation.reload).to have_attributes(closed_event_id: nil, last_error: "closure_receipt_missing")
    restart
    reconcile
    expect(client).not_to have_received(:update_pull_request_state).with(*coordinates, state: "open")
  end

  it "keeps temporary failures pending for retry" do
    cancel
    allow(client).to receive(:pull_request).and_raise(Github::Client::Error.new("Timeout", code: "R502-GITHUB-001"))
    expect { reconcile }.to raise_error(Github::Client::Error) { |error| expect(TransientFailure === error).to be(true) }
    expect(operation.reload).to have_attributes(last_error: "R502-GITHUB-001", pending: true)
    expect(workflow.reload.cancelled_at).to be_present
  end

  it "does not infer ownership when both bot identities are missing" do
    cancel
    allow(client).to receive(:app_bot_login).and_return(nil)
    remote["user"].delete("login")
    reconcile
    expect(operation.reload.last_error).to eq("unverified_provenance")
    expect(client).not_to have_received(:comment_pull_request_once)
    expect(client).not_to have_received(:update_pull_request_state)
  end

  it "rechecks provenance after posting the cancellation comment" do
    cancel
    allow(client).to receive(:comment_pull_request_once) do
      repository.pull_requests.find_by!(number: candidate.number).update!(human_created: true)
    end
    reconcile
    expect(operation.reload.last_error).to eq("unverified_provenance")
    expect(client).not_to have_received(:update_pull_request_state)
  end

  it "does not record a closure receipt without an event identity" do
    cancel
    transition.delete("id")
    reconcile
    expect(operation.reload).to have_attributes(closed_event_id: nil, last_error: "closure_receipt_missing")
    restart
    reconcile
    expect(client).not_to have_received(:update_pull_request_state).with(*coordinates, state: "open")
  end

  it "does not reopen a different closure by the same bot" do
    cancel
    reconcile
    restart
    transition["id"] = 456
    reconcile
    expect(operation.reload.last_error).to eq("closure_not_verified")
    expect(client).not_to have_received(:update_pull_request_state).with(*coordinates, state: "open")
  end

  it "rechecks the closure after looking up the branch" do
    cancel
    reconcile
    restart
    allow(client).to receive(:ref) { transition["id"] = 456 }
    reconcile
    expect(operation.reload.last_error).to eq("closure_not_verified")
    expect(client).not_to have_received(:update_pull_request_state).with(*coordinates, state: "open")
  end

  it "does not reopen a proposal merged during the branch lookup" do
    cancel
    reconcile
    restart
    allow(client).to receive(:ref) { remote["merged"] = true }
    reconcile
    expect(operation.reload.last_error).to eq("closure_not_verified")
    expect(client).not_to have_received(:update_pull_request_state).with(*coordinates, state: "open")
  end

  it "refuses a repository moved to a different project" do
    cancel
    repository.update_column(:project_id, create(:project).id)
    reconcile
    expect(client).not_to have_received(:pull_request)
    expect(operation.reload.last_error).to eq("foreign_project")
  end

  it "leaves release resume alone when its close job has not run" do
    cancel
    workflow.update!(closer_staging_verified_at: Time.current)
    expect(Agents::Workflows::ResumeRelease.call(workflow:, actor: nil)).to be_ok
    reconcile
    expect(ticket.reload.agent_workflow.id).to eq(workflow.id)
    expect(workflow.reload.closer_staging_verified_at).to be_present
    expect(client).not_to have_received(:pull_request)
    expect(operation.reload.last_error).to eq("stale_workflow")
  end
end
