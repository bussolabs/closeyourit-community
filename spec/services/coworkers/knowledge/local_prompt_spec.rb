# frozen_string_literal: true

require "rails_helper"

RSpec.describe "Local legacy prompt boundaries" do
  let(:organization) { create(:organization) }
  let(:membership) { create(:membership, organization:, role: :owner) }
  let(:account) { membership.account }
  let(:project) { create(:project, organization:) }
  let(:puck) { personal("Reader") }

  around do |example|
    previous = ENV["COWORKERS_ENABLED"]
    ENV["COWORKERS_ENABLED"] = "true"
    example.run
  ensure
    ENV["COWORKERS_ENABLED"] = previous
  end

  def personal(name)
    Coworkers::Puck.create!(organization:, account:, name:, instructions: "Review", memory: "Personal note")
  end

  def queue(person = puck, **options)
    Coworkers::Start.call(puck: person, account:, kind: "chat", input: "Review", **options)
  end

  def read(run) = Coworkers::Knowledge::LocalPrompt.read(run)

  it "rechecks the original membership without expanding the scope" do
    project
    run = queue
    expect(read(run).fetch("approvedMemory")).to eq("Personal note")
    extra = create(:project, organization:)
    expect(read(run)).to eq(run.context)
    expect(Coworkers::Scope.snapshot(run).project_ids).not_to include(extra.id)
    membership.update!(role: :member)
    expect(read(run)).to be_nil
  end

  it "rejects a stale role, a replacement membership and malformed contexts" do
    run = queue
    membership.destroy!
    create(:membership, organization:, account:, role: :owner)
    expect(read(run)).to be_nil
    missing = queue(personal("Other"))
    missing.update!(context: {})
    expect(read(missing)).to be_nil
    expect(Ai::Configuration).not_to receive(:current)
    expect(Open3).not_to receive(:popen2)
    Coworkers::ExecuteJob.perform_now(missing.id)
    expect(missing.reload.status).to eq("stopped")
  end

  it "rejects a withdrawn learned note and a changed owner preference before use" do
    project
    origin = queue
    origin.update!(status: "completed")
    note = puck.memory_notes.create!(body: "Learned", run: origin, status: "active", scope: { "project_ids" => [ project.id ] })
    run = queue
    expect(read(run).fetch("learnedMemory")).to eq([ "Learned" ])
    note.update!(status: "dismissed")
    expect(read(run)).to be_nil
    other = personal("Other")
    next_run = queue(other)
    other.update!(memory: "Changed")
    expect(read(next_run)).to be_nil
  end

  it "never stores personal notes, conversations, thread excerpts or active tasks on child or grandchild prompts" do
    root = queue
    delegate = personal("Delegate")
    delegate.runs.create!(kind: "chat", status: "completed", input: "Private history", account:)
    delegate.memory_notes.create!(body: "Private learned", status: "active")
    child = queue(delegate, parent_run: root, thread: { "text" => "Private thread" })
    leaf = queue(personal("Editor"), parent_run: child)
    [ child, leaf ].each do |run|
      expect(read(run)).to be_present
      expect(run.context.to_json).not_to include("Private history", "Private learned", "Personal note", "Private thread")
      expect(run.context.fetch("railsTools").pluck("name")).not_to include("remember")
      expect do
        Coworkers::Tools.call(run:, call_id: "remember", name: "remember", args: { note: "Unapproved" })
      end.to raise_error(Coworkers::Tools::UnknownCall)
    end
    root.update!(stop_requested: true)
    expect(read(leaf)).to be_nil
  end

  it "does not reuse a learned note after a loss of organization scope with identical project access" do
    project
    origin = queue
    origin.update!(status: "completed")
    puck.memory_notes.create!(body: "Learned", status: "active", run: origin, scope: origin.scope.slice("project_ids"))
    create(:project_membership, account:, project:)
    membership.update!(role: :member)
    expect(queue.context.fetch("learnedMemory")).to be_empty
  end

  it "prevents a tool from persisting private notes or forwarding work after a revocation" do
    run = queue(input: "Ask Delegate")
    delegate = personal("Delegate")
    membership.update!(role: :member)
    %w[remember hand_off].each do |name|
      expect do
        Coworkers::Tools.call(run:, call_id: name, name:, args: { note: "Secret", puck: delegate.name, request: "Secret" })
      end.to raise_error(Coworkers::Tools::UnknownCall)
    end
    expect(delegate.runs).to be_empty
    expect(puck.memory_notes).to be_empty
  end

  it "keeps an orphaned delegation out of personal history" do
    root = queue
    delegate = personal("Child")
    child = queue(delegate, parent_run: root, input: "Specialist only")
    child.update!(status: "completed")
    root.destroy!
    expect(child.reload.parent_run_id).to be_nil
    expect(queue(delegate).context.fetch("history").pluck("input")).not_to include("Specialist only")
  end

  it "does not forward private requests to a legacy team puck" do
    run = queue(input: "Ask Legacy")
    delegate = Coworkers::Puck.create!(organization:, account:, visibility: "team", project:, name: "Legacy", instructions: "Review")
    result = Coworkers::Tools.call(run:, call_id: "one", name: "hand_off", args: { puck: delegate.name, request: "Secret" })
    expect(result).to have_key(:error)
    expect(delegate.runs).to be_empty
  end

  it "refuses another person's puck and a changed handoff" do
    stranger = create(:membership, organization:).account
    foreign = Coworkers::Puck.create!(organization:, account: stranger, name: "Private", instructions: "Review")
    prompt = ->(person, parent) { Coworkers::Knowledge::LocalPrompt.prepare(puck: person, account:, parent:, scope: {}, kind: "chat", input: "x", thread: nil) }
    expect { prompt.call(foreign, nil) }.to raise_error(ActiveRecord::RecordNotFound)
    root = queue
    shared = Coworkers::Puck.create!(organization:, account:, visibility: "team", project:, name: "Shared", instructions: "Review")
    expect { prompt.call(shared, root) }.to raise_error(ActiveRecord::RecordNotFound)
    child = queue(personal("Child"), parent_run: root)
    child.update!(input: "Changed after the handoff")
    expect(read(child)).to be_nil
    root.update_columns(scope: root.scope.merge("listed" => false))
    expect(read(root)).to be_nil
    root.update!(status: "completed")
    expect(read(root)).to be_nil
  end

  it "drops out-of-scope history even without a tool call and keeps legacy shared prompts free of personal notes" do
    membership.update!(role: :member)
    owner = create(:membership, organization:, role: :owner).account
    stored = { "listed" => true, "project_ids" => [ project.id ] }
    puck.runs.create!(kind: "chat", account:, status: "completed", input: "Secret history", scope: stored)
    puck.runs.create!(kind: "task", account:, status: "running", input: "Secret task", scope: stored)
    expect(queue.context.to_json).not_to include("Secret history", "Secret task")
    create(:project_membership, account:, project:)
    shared = Coworkers::Puck.create!(organization:, account: owner, visibility: "team", project:, name: "Shared",
                                     instructions: "Review", memory: "Owner secret")
    shared.runs.create!(kind: "chat", account: owner, status: "completed", input: "Other conversation", scope: stored)
    run = queue(shared)
    expect(read(run)).to be_present
    expect(run.context.to_json).not_to include("Other conversation", "Owner secret")
  end
end
