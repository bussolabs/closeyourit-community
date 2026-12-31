# frozen_string_literal: true

require "rails_helper"
require_relative "../plans/examples"

RSpec.describe "Delivering a local file change" do
  include_context "local plan operator"

  let(:target) { { check: "files_v1", folder: "docs", writes: [ "docs/guide.md" ] } }
  let(:digest) { "a" * 64 }
  let(:evidence) do
    { "base" => digest, "test" => "b" * 64, "examples" => 3, "failures" => 0,
      "files" => [ { "path" => "docs/guide.md", "digest" => "c" * 64, "lines" => 12 } ] }
  end

  before { expect(decide(prepare(**target).value)).to be_ok }

  def events(**input)
    Coworkers::Assignments::Dispatch.call(device:, operation: :events, input: input.stringify_keys).value.fetch(:events)
  end

  def renewed
    expect(dispatch(:claim)).to be_ok
    assignment.events.where(kind: "reserved").update_all(created_at: Agents::Leases::Clock.current - 16.seconds)
    expect(dispatch(:renew)).to be_ok
  end

  it "offers file work only to a Mac that asks for it" do
    expect(events).to be_empty
    expect(events(check: "files_v1")).to eq([ { assignment_id: assignment.id, version: 1 } ])
    expect(Coworkers::Assignments::Dispatch.call(device:, operation: :events, input: { "check" => "shell" })).to be_err
  end

  it "gives the Mac the approved request and nothing it could run" do
    original = ticket.description
    ticket.update_columns(description: "Do something else.")
    expect(dispatch(:claim)).to be_err # The approved content changed.

    ticket.update_columns(description: original)
    receipt = dispatch(:claim).value
    expect(receipt).to include(check: "files_v1", project_id: project.id)
    expect(receipt.fetch(:brief)).to include("objective" => ticket.title, "folder" => "docs", "writes" => [ "docs/guide.md" ])
    expect(receipt.fetch(:brief).keys).to contain_exactly("objective", "description", "criteria", "folder", "writes")
  end

  it "records the change with its tests and answers a repeated delivery with the same proof" do
    renewed
    proof = dispatch(:deliver, outcome: "passed", evidence:).value
    expect(proof).to include(check: "files_v1", outcome: "passed", attempt_id: attempt)
    expect(proof.fetch(:change)).to include("base" => digest, "examples" => 3, "failures" => 0, "files" => evidence["files"])
    expect(proof.dig(:change, "digest")).to match(/\A[0-9a-f]{64}\z/)
    expect(dispatch(:deliver, outcome: "passed", evidence:).value).to eq(proof)
    expect(dispatch(:deliver, outcome: "passed", evidence: evidence.merge("base" => "d" * 64))).to be_err
    expect(ticket.reload.execution_claim_id).to be_nil
    expect(ticket.status.category_done?).to be(false)
    expect(Coworkers::Assignments::Presentation.new.detail(assignment.reload).fetch(:proof)).to eq(proof.stringify_keys)
  end

  it "never presents failed or missing tests as verified work" do
    renewed
    [ nil, evidence.merge("failures" => 1), evidence.merge("examples" => 0), evidence.merge("files" => []),
      evidence.merge("files" => [ evidence["files"].first.merge("path" => "docs/other.md") ]),
      evidence.merge("files" => evidence["files"] * 2), evidence.merge("base" => "short"), evidence.merge("extra" => 1) ].each do |wrong|
      expect(dispatch(:deliver, outcome: "passed", evidence: wrong)).to be_err
    end
    expect(assignment.reload.status).to eq("reserved")
    expect(dispatch(:deliver, outcome: "failed", evidence: evidence.merge("failures" => 2))).to be_ok
    expect(assignment.reload.events.last.reason).to eq("failed")
  end

  it "resumes an interrupted change and lets the owner stop it" do
    expect(dispatch(:claim)).to be_ok
    expect(dispatch(:recover, phase: "before_effect").value).to include(status: "resume", check: "files_v1")
    expect(Coworkers::Assignments::MacControls.call(organization:, account:).value.rows.map(&:id)).to eq([ assignment.id ])
    entry = assignment
    expect(Coworkers::Assignments::RequestStop.call(organization:, account:, assignment_id: entry.id, version: entry.version,
                                                    attempt_id: attempt)).to be_ok
    expect(dispatch(:recover, phase: "before_effect").value).to include(status: "stop_requested")
    expect(dispatch(:deliver, outcome: "passed", evidence:)).to be_err
    expect(dispatch(:stop, phase: "before_effect").value).to include(status: "stopped")
  end
end
