# frozen_string_literal: true

require "rails_helper"

# CYRA-1149 — the open tickets that look forgotten, in five groups, each row with its reason.
RSpec.describe Ticketing::Tidy::Detect do
  let(:organization) { create(:organization) }
  let(:project) { create(:project, organization:) }
  let(:repository) { create(:github_repository, project:) }

  def ticket(**attributes)
    create(:ticket, organization:, project:, **attributes)
  end

  def aged(record, days)
    record.update_columns(created_at: days.days.ago, updated_at: days.days.ago)
    record
  end

  def merged(record)
    create(:github_pull_request, repository:, ticket: record, state: :merged)
  end

  def embed(record, vector)
    record.update_columns(embedding: vector, embedding_checksum: "x", embedded_at: Time.current,
                          embedding_version: Ai::Constants::EMBEDDING_VERSION)
  end

  def report(tickets: Ticketing::Ticket.where(project_id: project.id)) = described_class.call(tickets:).value

  def tickets_in(key, from: report) = from.group(key).entries.map(&:ticket)

  it "lists the five groups in order, empty when no open ticket looks forgotten" do
    ticket

    result = report

    expect(result.groups.map(&:key)).to eq(%i[merged agent_done error_gone duplicates stale])
    expect(result).to be_empty
  end

  it "puts tickets whose change is merged in the merged group, with the change number in the reason" do
    tickets = Array.new(3) { ticket }
    requests = tickets.map { |record| merged(record) }

    group = report.group(:merged)

    expect(group.entries.map(&:ticket)).to match_array(tickets)
    expect(group.total).to eq(3)
    expect(group.entries.map(&:reason)).to match_array(requests.map { |request| include("##{request.number}") })
  end

  it "leaves out a ticket that still has a change open" do
    record = ticket
    merged(record)
    create(:github_pull_request, repository:, ticket: record, state: :open)

    expect(tickets_in(:merged)).to be_empty
  end

  it "leaves out closed tickets" do
    done = create(:ticket_status, :done, organization:)
    record = ticket(status: done)
    merged(record)

    expect(report).to be_empty
  end

  it "puts a ticket idle for 61 days in the stale group, and not one idle for 59" do
    old = aged(ticket, 61)
    aged(ticket, 59)

    group = report.group(:stale)

    expect(group.entries.map(&:ticket)).to eq([ old ])
    expect(group.entries.sole.reason).to include("61")
  end

  it "counts a recent history event or comment as activity" do
    with_event = aged(ticket, 90)
    create(:ticket_event, ticket: with_event, created_at: 3.days.ago)
    with_comment = aged(ticket, 90)
    create(:ticket_comment, organization:, ticket: with_comment, created_at: 3.days.ago)

    expect(tickets_in(:stale)).to be_empty
  end

  it "puts a ticket whose linked error is resolved or quiet for 30 days in the error group" do
    resolved = ticket
    create(:error_group, :resolved, project:, ticket: resolved)
    quiet = ticket
    create(:error_group, project:, ticket: quiet, last_seen_at: 31.days.ago)
    alive = ticket
    create(:error_group, project:, ticket: alive, last_seen_at: 2.days.ago)

    group = report.group(:error_gone)

    expect(group.entries.map(&:ticket)).to contain_exactly(resolved, quiet)
    expect(group.entries.find { |entry| entry.ticket == resolved }.reason).to eq(I18n.t("member.tickets.tidy.reasons.error_resolved"))
    expect(group.entries.find { |entry| entry.ticket == quiet }.reason).to include(I18n.l(31.days.ago.to_date, format: :long))
  end

  it "puts a ticket whose automated run is finished in the agent group, not one cancelled" do
    finished = ticket
    create(:agent_workflow, ticket: finished, completed_at: 1.day.ago)
    cancelled = ticket
    create(:agent_workflow, ticket: cancelled, completed_at: 1.day.ago, cancelled_at: 1.day.ago)

    expect(tickets_in(:agent_done)).to eq([ finished ])
  end

  it "pairs two open tickets of the same project that describe the same thing" do
    first = ticket
    twin = ticket
    other = ticket
    embed(first, basis_vector(1))
    embed(twin, blend_vector(1, 2, weight: 0.99))
    embed(other, basis_vector(5))

    pair = report.group(:duplicates).entries.sole

    expect([ pair.ticket, pair.twin ]).to contain_exactly(first, twin)
    expect(pair.similarity).to be >= Ticketing::Constants::DUPLICATE_GATE_SIMILARITY
    expect(pair.reason).to include("#{pair.similarity}%")
  end

  it "never pairs tickets of two different projects" do
    first = ticket
    elsewhere = create(:ticket, organization:, project: create(:project, organization:))
    embed(first, basis_vector(1))
    embed(elsewhere, basis_vector(1))

    expect(report(tickets: Ticketing::Ticket.all).group(:duplicates)).to be_empty
  end

  it "keeps each ticket in one group only, the first that claims it" do
    record = aged(ticket, 61)
    merged(record)

    result = report

    expect(tickets_in(:merged, from: result)).to eq([ record ])
    expect(tickets_in(:stale, from: result)).to be_empty
    expect(result.total).to eq(1)
  end

  it "shows only the tickets of the scope it receives" do
    hidden_project = create(:project, organization:)
    hidden = create(:ticket, organization:, project: hidden_project)
    create(:github_pull_request, repository: create(:github_repository, project: hidden_project), ticket: hidden, state: :merged)

    expect(report).to be_empty
  end

  it "shows at most the group limit and counts the rest" do
    stub_const("Ticketing::Constants::TIDY_GROUP_LIMIT", 2)
    Array.new(3) { aged(ticket, 70) }

    group = report.group(:stale)

    expect(group.entries.size).to eq(2)
    expect(group.total).to eq(3)
  end
end
