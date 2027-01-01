# frozen_string_literal: true

require "rails_helper"

RSpec.describe Coworkers::Assignments::Preview do
  let(:organization) { create(:organization) }
  let(:account) { create(:membership, organization:, role: :owner).account }
  let(:project) { create(:project, organization:) }
  let(:priority) { create(:ticket_priority, organization:, id: "11111111-1111-4111-8111-111111111111") }
  let(:ticket) { create(:ticket, organization:, project:, priority:, reviewer: nil, title: "Export", description: "As a file") }
  let(:run) do
    puck = Coworkers::Puck.create!(organization:, account:, name: "Reader", instructions: "Review")
    puck.runs.create!(kind: "chat", status: "completed", input: "Check", account:, scope: Coworkers::Scope.capture(account:, organization:, puck:))
  end

  def content_version
    described_class.payload(run:, ticket: ticket.reload, version: 0, expires_at: nil).fetch("content_version")
  end

  def attach(filename, content_type, body)
    ticket.files.attach(io: StringIO.new(body), filename:, content_type:, identify: false)
  end

  # Every proposal that waits for an answer stores this digest: computed another way, none could be approved.
  it "gives the same ticket and the same files the same version, release after release" do
    expect(content_version).to eq("d3be195fb41a07ea33c1d505e5dc2516925bcbbbd4e69ebde64176f60e96e5c8")

    attach("brief.pdf", "application/pdf", "%PDF-1.4")
    attach("note.txt", "text/plain", "hello")
    expect(content_version).to eq("f346bf8452d45aafd3e61c71d1ba737276fa4b2e5ebceede92907c804101db68")
  end

  it "gives another version when a file is added, renamed or taken away, without reading its bytes" do
    expect_any_instance_of(ActiveStorage::Blob).not_to receive(:download)
    versions = [ content_version ]
    attach("note.txt", "text/plain", "hello")
    versions << content_version
    ticket.files_attachments.sole.blob.update!(filename: "other.txt")
    versions << content_version
    expect(versions.uniq.size).to eq(3)

    ticket.files_attachments.sole.destroy!
    expect(content_version).to eq(versions.first)
  end
end
