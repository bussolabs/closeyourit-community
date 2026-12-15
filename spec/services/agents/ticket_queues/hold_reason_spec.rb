# frozen_string_literal: true

require "rails_helper"

# CYRA-1391 — an open allowed ticket the queue does not offer says which of the queue's own filters holds it.
RSpec.describe Agents::TicketQueues::HoldReason, type: :service do
  let(:organization) { create(:organization) }
  let(:project) { create(:project, organization:, key: "CYAU") }
  let!(:repository) { create(:github_repository, project:) }
  let!(:host) do
    service_account = Accounts::Service::Create.call(organization:, name: "Host SA", project_ids: [ project.id ]).value
    create(:agent_host, organization:, service_account:, last_heartbeat_at: Time.current,
                        repositories: [ project.key ], runtimes: [ { "name" => "claude", "present" => true } ])
  end
  let(:author) { create(:account).tap { |a| create(:membership, account: a, organization:, role: :member) } }

  def ready_ticket(phase = "triage")
    ticket = create(:ticket, :agent_workable, organization:, project:, with_agent_workflow: true)
    pronta_per!(ticket.agent_workflow, phase)
    ticket
  end

  def reason(ticket) = described_class.call(ticket: ticket.reload)

  def offered_ids = Agents::TicketQueues::Candidates.new(project:, host:).relation.pluck(:id)

  it "gives no reason for a ticket the queue offers" do
    ticket = ready_ticket

    expect(reason(ticket)).to be_nil
    expect(offered_ids).to include(ticket.id)
  end

  it "names an open blocking question" do
    ticket = ready_ticket
    Ticketing::Question.create!(ticket:, author:, body: "Which way?", blocking: true)

    expect(reason(ticket)).to eq(:blocking_question)
    expect(offered_ids).not_to include(ticket.id)
  end

  it "names an open prerequisite" do
    ticket = ready_ticket
    blocker = create(:ticket, organization:, project:, with_agent_workflow: true)
    create(:ticket_dependency, ticket:, blocker:, created_by: author)

    expect(reason(ticket)).to eq(:prerequisite)
    expect(offered_ids).not_to include(ticket.id)
  end

  it "names a plan that waits for its approval" do
    ticket = ready_ticket("planner")
    ticket.agent_workflow.update!(planned_at: Time.current)

    expect(reason(ticket)).to eq(:plan_awaiting_approval)
    expect(offered_ids).not_to include(ticket.id)
  end

  # CYRA-1402 — triage asked and the round is open: the run waits for an answer, not for a step.
  def asking_ticket
    ticket = ready_ticket
    workflow = ticket.agent_workflow
    workflow.update!(triage_started_at: Time.current)
    round = Agents::Clarifications::Ask.call(workflow:, attempt: create(:agent_attempt, workflow:),
                                             questions: [ "Which way?" ], author: host.service_account).value
    [ ticket, round ]
  end

  it "names a triage that waits for the answer to its question" do
    ticket, round = asking_ticket

    expect(reason(ticket)).to eq(:awaiting_answer)
    expect(described_class.open_round(ticket.agent_workflow)).to eq(round)
    expect(round.question_comment).to be_present
    expect(offered_ids).not_to include(ticket.id)
  end

  it "stops naming the question once it is answered" do
    ticket, round = asking_ticket
    result = Agents::Clarifications::Settle.call(clarification: round, author:, answers: [ "This way." ])

    expect(result).to be_ok
    expect(described_class.open_round(ticket.reload.agent_workflow)).to be_nil
    expect(reason(ticket)).to be_nil
    expect(offered_ids).to include(ticket.id)
  end

  it "names a step under way when triage started without asking" do
    ticket = ready_ticket
    ticket.agent_workflow.update!(triage_started_at: Time.current)

    expect(reason(ticket)).to eq(:step_running)
  end

  it "lets a stop win over an open question" do
    ticket, = asking_ticket
    ticket.agent_workflow.update_columns(blocked_at: Time.current, blocked_phase: "triage", blocked_kind: "agent_blocked", blocked_reason: "Stuck")

    expect(reason(ticket)).to eq(:stopped)
  end

  it "ignores an old open round once triage is over" do
    ticket, round = asking_ticket
    ticket.agent_workflow.update!(triaged_at: Time.current, planned_at: Time.current)

    expect(round.reload.answered_at).to be_nil
    expect(described_class.open_round(ticket.agent_workflow)).to be_nil
    expect(reason(ticket)).to eq(:plan_awaiting_approval)
  end

  it "names a run that is stopped" do
    ticket = ready_ticket
    ticket.agent_workflow.update_columns(blocked_at: Time.current, blocked_phase: "triage", blocked_kind: "agent_blocked", blocked_reason: "Stuck")

    expect(reason(ticket)).to eq(:stopped)
  end

  it "names a project no machine serves" do
    other = create(:project, organization:, key: "CYRB")
    create(:github_repository, project: other)
    ticket = create(:ticket, :agent_workable, organization:, project: other, with_agent_workflow: true)
    pronta_per!(ticket.agent_workflow, "triage")

    expect(reason(ticket)).to eq(:no_machine)
  end

  it "gives no reason for a ticket that is not allowed or is done" do
    ticket = ready_ticket
    ticket.update_columns(agent_eligibility: Ticketing::Ticket.agent_eligibilities[:pending])

    expect(reason(ticket)).to be_nil
  end

  it "matches the first queue filter and the refined waiting reason without counting offered tickets" do
    ready_ticket
    ticket = ready_ticket
    Ticketing::Question.create!(ticket:, author:, body: "Which way?", blocking: true)
    create(:ticket_dependency, ticket:, blocker: ready_ticket, created_by: author)
    waiting = ready_ticket("planner")
    waiting.agent_workflow.update!(planned_at: Time.current)
    asking_ticket
    create(:ticket, :agent_workable, organization:, project:)
    expected = project.tickets.filter_map { |item| reason(item) }.tally
    expect(expected.keys).to include(:no_run, :blocking_question, :plan_awaiting_approval, :awaiting_answer)
    expect(described_class.counts(projects: [ project ])).to eq(expected)
  end

  it "counts a project-wide test account hold before any ticket-level reason" do
    project.environments << create(:environment, organization:, code: "staging", label: "Staging")
    ready_ticket
    create(:ticket, :agent_workable, organization:, project:)
    expect(described_class.counts(projects: [ project ])).to eq(test_account: 2)
  end
end
