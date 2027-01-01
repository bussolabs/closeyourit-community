# frozen_string_literal: true

require "rails_helper"

RSpec.describe Coworkers::Assignments::Route do
  let(:organization) { create(:organization) }
  let(:account) { create(:membership, organization:, role: :owner).account }
  let(:project) { create(:project, organization:) }
  let!(:ticket) { create(:ticket, organization:, project:) }
  let(:proposal) do
    puck = Coworkers::Puck.create!(organization:, account:, name: "Reader", instructions: "Review")
    run = puck.runs.create!(kind: "chat", status: "completed", input: "Check", account:,
                            scope: Coworkers::Scope.capture(account:, organization:, puck:))
    run.action_proposals.create!(organization:, account:, kind: :start_agent_work,
                                 payload: { ticket_id: ticket.id, project_id: project.id, destination: "puckies",
                                            execution_version: 0, expires_at: 1.hour.from_now.iso8601 })
  end

  # Read again each time, as Confirm and Claim do under their lock.
  def open_to_puckies?
    described_class.new(proposal:, account:, organization:).valid?(Ticketing::Ticket.find(ticket.id), 0)
  end

  it "takes a ticket as it was created, with nothing else prepared for it" do
    expect(open_to_puckies?).to be(true)
  end

  it "waits while the project is paused" do
    project.update!(paused: true)
    expect(open_to_puckies?).to be(false)

    project.update!(paused: false)
    expect(open_to_puckies?).to be(true)
  end

  it "refuses a ticket from the moment it is closed" do
    expect(open_to_puckies?).to be(true)

    ticket.update!(status: create(:ticket_status, :done, organization:))
    expect(open_to_puckies?).to be(false)
  end

  it "waits for the test account of a project that has a staging environment" do
    project.environments << create(:environment, organization:, code: "staging", label: "Staging")
    expect(open_to_puckies?).to be(false)

    project.update!(test_access_not_needed: true)
    expect(open_to_puckies?).to be(true)
  end

  it "waits until every prerequisite is closed" do
    blocker = create(:ticket, organization:, project:, status: create(:ticket_status, :in_progress, organization:))
    create(:ticket_dependency, ticket:, blocker:)
    expect(open_to_puckies?).to be(false)

    blocker.update!(status: create(:ticket_status, :done, organization:))
    expect(open_to_puckies?).to be(true)
  end

  it "waits for the answer to a blocking question, not for the others" do
    Ticketing::Question.create!(ticket:, author: account, body: "Which colour?", blocking: false)
    expect(open_to_puckies?).to be(true)

    question = Ticketing::Question.create!(ticket:, author: account, body: "Which folder?", blocking: true)
    expect(open_to_puckies?).to be(false)

    question.update!(closed_at: Time.current)
    expect(open_to_puckies?).to be(true)
  end

  it "waits while a person holds the ticket, and no longer than that" do
    lease = create(:ticket_lease, ticket:, account:)
    expect(open_to_puckies?).to be(false)

    lease.update!(expires_at: 1.second.ago)
    expect(open_to_puckies?).to be(true)
  end

  it "leaves to people a ticket a person kept for them, whatever a machine thought of it" do
    ticket.update!(agent_eligibility: :blocked, agent_eligibility_source: :automatic)
    expect(open_to_puckies?).to be(true)

    ticket.update!(agent_eligibility_source: :human)
    expect(open_to_puckies?).to be(false)

    ticket.update!(agent_eligibility: :allowed)
    expect(open_to_puckies?).to be(true)
  end
end
