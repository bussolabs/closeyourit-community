# frozen_string_literal: true

require "rails_helper"

RSpec.describe Agents::Conversations::Search do
  let(:organization) { create(:organization) }
  let(:project) { create(:project, organization:) }
  let(:hidden_project) { create(:project, organization:) }

  def conversation(project:, messages:, created_at: Time.current)
    ticket = create(:ticket, organization:, project:, with_agent_workflow: true)
    attempt = create(:agent_attempt, workflow: ticket.agent_workflow, organization:)
    Agents::AttemptConversation.create!(attempt:, messages:, created_at:)
  end

  def search(query, tickets: Ticketing::Ticket.where(project_id: project.id))
    described_class.call(query:, organization:, tickets:)
  end

  it "finds every attempt that met an error code, with its ticket and the message that names it" do
    first = conversation(project:, messages: [ { role: "user", text: "Fix it" }, { role: "tool", text: "raised LeaseExpired at claim" } ])
    second = conversation(project:, messages: [ { role: "assistant", text: "leaseexpired again" } ])
    conversation(project:, messages: [ { role: "assistant", text: "All green" } ])

    hits = search("LeaseExpired")

    expect(hits.map(&:attempt)).to contain_exactly(first.attempt, second.attempt)
    first_hit = hits.find { |hit| hit.attempt == first.attempt }
    expect(first_hit).to have_attributes(ticket: first.attempt.workflow.ticket, message_index: 1, role: "tool",
                                         snippet: "raised LeaseExpired at claim")
  end

  it "matches file paths and quoted text literally" do
    found = conversation(project:, messages: [ { role: "tool", text: %(Error in app/models/x.rb: "bad\\path") } ])

    expect(search("app/models/x.rb").map(&:attempt)).to eq([ found.attempt ])
    expect(search(%("bad\\path")).map(&:attempt)).to eq([ found.attempt ])
    expect(search("100%")).to be_empty
  end

  it "leaves out the tickets the reader cannot see and other organizations" do
    conversation(project: hidden_project, messages: [ { role: "tool", text: "LeaseExpired" } ])
    other = create(:project)
    other_ticket = create(:ticket, organization: other.organization, project: other, with_agent_workflow: true)
    Agents::AttemptConversation.create!(attempt: create(:agent_attempt, workflow: other_ticket.agent_workflow),
                                        messages: [ { role: "tool", text: "LeaseExpired" } ])

    expect(search("LeaseExpired", tickets: Ticketing::Ticket.where(project_id: [ project.id, other.id ]))).to be_empty
  end

  it "skips conversations past their retention, matches on the JSON keys and too short queries" do
    conversation(project:, messages: [ { role: "tool", text: "LeaseExpired" } ], created_at: 31.days.ago)
    conversation(project:, messages: [ { role: "assistant", text: "Done" } ])

    expect(search("LeaseExpired")).to be_empty
    expect(search("assistant")).to be_empty
    expect(search("Do")).to be_empty
  end
end
