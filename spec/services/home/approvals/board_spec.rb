# frozen_string_literal: true

require "rails_helper"

# CYRA-592 — the queue as a table: grouped by kind of decision, cut into pages.
RSpec.describe Home::Approvals::Board do
  let(:organization) { create(:organization) }
  let(:account) { create(:account) }
  let!(:membership) { create(:membership, account:, organization:, role: :owner) }
  let(:project) { create(:project, organization:) }
  let(:visible_projects) { Projects::Project.where(organization_id: organization.id) }
  let(:visible_tickets) { Ticketing::Ticket.where(project_id: visible_projects.select(:id)) }
  let(:review_status) { create(:ticket_status, :in_review, organization:) }

  def board(state: nil, **options)
    batch = Home::Approvals::Queue.call(account:, organization:, visible_projects:, visible_tickets:, state:)
    described_class.call(batch:, **options)
  end

  def create_review(waiting_for:)
    create(:ticket, organization:, project:, status: review_status, reviewer: account)
      .tap { |ticket| ticket.update_column(:updated_at, waiting_for.ago) }
  end

  def keys(plan) = plan.page.records.map(&:key)

  # CYRA-899 — the groups follow the order of the state filter, whatever waits for longer.
  it "groups the rows by kind of decision, in the order of the filter" do
    request = create(:secret_change_request, project:, organization:, requested_by: create(:account), created_at: 1.year.ago)
    reviews = [ create_review(waiting_for: 2.days), create_review(waiting_for: 1.day) ]
    asked = create_review(waiting_for: 3.days)
    comment = asked.comments.create!(body: "Which environment?", author: account)
    Ticketing::Event.create!(organization:, ticket: asked, actor: account, actor_name: account.name,
                             action: Home::Approvals::Decide::ASK_ACTION, data: { "comment_id" => comment.id })

    groups = board.groups

    expect(groups.map(&:state)).to eq(%w[review secret_change waiting])
    expect(groups.map { |group| group.rows.map(&:key) })
      .to eq([ reviews.map { |ticket| "review:#{ticket.id}" }, [ "secret_change:#{request.id}" ], [ "review:#{asked.id}" ] ])
    expect(groups.map(&:size)).to eq([ 2, 1, 1 ])
  end

  # CYRA-998 — the same order of the queue unless the shortest wait is asked for.
  it "keeps the oldest on top, and turns round on request" do
    old, recent = [ 3.days, 1.hour ].map { |wait| "review:#{create_review(waiting_for: wait).id}" }

    expect(keys(board)).to eq([ old, recent ])
    expect(keys(board(sort: "-wait"))).to eq([ old, recent ])
    expect(keys(board(sort: "wait"))).to eq([ recent, old ])
    expect(keys(board(sort: "made-up"))).to eq([ old, recent ])
  end

  it "cuts into pages, and the groups speak of the open page only" do
    3.times { |days| create_review(waiting_for: days.days) }

    first = board(per: 2)

    expect(first.page).to have_attributes(total: 3, total_pages: 2)
    expect(first.groups.map(&:size)).to eq([ 2 ])
    expect(board(per: 2, page: 2).groups.map(&:size)).to eq([ 1 ])
  end

  it "holds the rows of the state in force, and none when nothing waits" do
    create_review(waiting_for: 1.day)

    expect(keys(board(state: "review")).size).to eq(1)
    expect(board(state: "secret_change")).to have_attributes(groups: [], page: have_attributes(total: 0))
  end
end
