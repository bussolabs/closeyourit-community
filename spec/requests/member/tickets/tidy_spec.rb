# frozen_string_literal: true

require "rails_helper"

# CYRA-1149 — «Da riordinare»: the forgotten open tickets in five groups, bulk changes on the ticked
# ones and their undo — only the author, within 24 hours, once.
RSpec.describe "Member::Tickets — Da riordinare", type: :request do
  let(:org) { create(:organization) }
  let(:owner) { create(:account) }
  let(:colleague) { create(:account) }
  let(:member) { create(:account) }
  let(:project) { create(:project, organization: org) }
  let(:hidden_project) { create(:project, organization: org) }
  let(:open_status) { create(:ticket_status, organization: org, code: "open", label: "Open") }
  let!(:resolved) { create(:ticket_status, :done, organization: org, code: "resolved", position: 3) }
  let(:repository) { create(:github_repository, project:) }

  before do
    create(:membership, account: owner, organization: org, role: :owner)
    create(:membership, account: colleague, organization: org, role: :admin)
    create(:membership, account: member, organization: org, role: :member)
    create(:project_membership, account: member, project: project)
  end

  def sign_in(account)
    post login_path, params: { email: account.email, password: "Secret123!" }
  end

  def merged_ticket(on: project)
    create(:ticket, organization: org, project: on, status: open_status).tap do |ticket|
      repo = on == project ? repository : create(:github_repository, project: on)
      create(:github_pull_request, repository: repo, ticket:, state: :merged)
    end
  end

  # Fixtures built in a loop and assertions reloading each ticket repeat the same query on purpose:
  # they are not the page's N+1, which Prosopite keeps guarding on the requests themselves.
  def merged_tickets(count)
    allow_n_plus_one { Array.new(count) { merged_ticket } }
  end

  def open_tickets(count)
    allow_n_plus_one { Array.new(count) { create(:ticket, organization: org, project:, status: open_status) } }
  end

  def statuses_of(tickets)
    allow_n_plus_one { tickets.map { |ticket| ticket.reload.status } }
  end

  def bulk_close(account, tickets)
    sign_in(account)
    post tidy_changes_member_tickets_path, params: { ticket_ids: tickets.map(&:id), kind: "close" }
    Ticketing::BulkAction.order(:created_at).last
  end

  describe "GET /member/tickets/tidy" do
    it "shows the merged tickets in their group with the reason, ready to be closed together" do
      tickets = merged_tickets(3)
      sign_in(owner)

      get tidy_member_tickets_path

      expect(response).to have_http_status(:ok)
      expect(response.body).to include("data-test=\"tidy-group-merged\"")
      expect(response.body).to include(I18n.t("member.tickets.tidy.groups.merged.why"))
      tickets.each { |ticket| expect(response.body).to include("data-test=\"tidy-row-#{ticket.id}\"") }
      expect(response.body).to include("data-test=\"tidy-close-merged\"")
      expect(response.body).to include("data-test=\"tidy-counts\"")
      %w[merged agent_done error_gone duplicates stale].each do |key|
        expect(response.body).to include("data-test=\"tidy-group-#{key}\"")
      end
    end

    it "says the page is empty and offers no action when nothing looks forgotten" do
      create(:ticket, organization: org, project:, status: open_status)
      sign_in(owner)

      get tidy_member_tickets_path

      expect(response.body).to include("data-test=\"tickets-tidy-empty\"")
      expect(response.body).not_to include("data-test=\"tidy-close-")
      expect(response.body).not_to include("data-test=\"tidy-group-")
    end

    it "never shows a ticket of a project the reader does not see" do
      visible_ticket = merged_ticket
      hidden_ticket = merged_ticket(on: hidden_project)
      sign_in(member)

      get tidy_member_tickets_path

      expect(response.body).to include("data-test=\"tidy-row-#{visible_ticket.id}\"")
      expect(response.body).not_to include(hidden_ticket.code)
    end

    it "shows probable duplicates as a pair, each side closable as a duplicate of the other" do
      first, twin = open_tickets(2)
      [ [ first, basis_vector(3) ], [ twin, blend_vector(3, 4, weight: 0.99) ] ].each do |ticket, vector|
        ticket.update_columns(embedding: vector, embedding_checksum: "x", embedded_at: Time.current,
                              embedding_version: Ai::Constants::EMBEDDING_VERSION)
      end
      sign_in(owner)

      get tidy_member_tickets_path

      expect(response.body).to include("data-test=\"tidy-close-duplicate-#{first.id}\"")
      expect(response.body).to include("data-test=\"tidy-close-duplicate-#{twin.id}\"")
    end
  end

  describe "POST /member/tickets/tidy/changes" do
    it "closes the selected tickets together and offers the undo" do
      tickets = merged_tickets(3)

      action = bulk_close(owner, tickets)

      expect(response).to redirect_to(tidy_member_tickets_path)
      expect(statuses_of(tickets)).to all(eq(resolved))
      follow_redirect!
      expect(response.body).to include("data-test=\"tidy-undo-button-#{action.id}\"")
    end

    it "does not touch a ticket of a project the reader does not see" do
      visible_ticket = merged_ticket
      hidden_ticket = merged_ticket(on: hidden_project)
      sign_in(member)

      post tidy_changes_member_tickets_path, params: { ticket_ids: [ visible_ticket.id, hidden_ticket.id ], kind: "close" }

      expect(hidden_ticket.reload.status).to eq(open_status)
    end

    it "refuses an empty selection with a message" do
      sign_in(owner)

      post tidy_changes_member_tickets_path, params: { kind: "close" }

      expect(response).to redirect_to(tidy_member_tickets_path)
      expect(flash[:alert]).to eq(I18n.t("member.tickets.tidy.errors.no_selection"))
    end
  end

  describe "POST /member/tickets/tidy/duplicates" do
    it "rejects a ticket marked as its own duplicate" do
      ticket = open_tickets(1).sole
      create(:ticket_status, :done, organization: org, code: "closed", position: 4)
      sign_in(owner)

      post tidy_duplicates_member_tickets_path(ticket_id: ticket.id, twin_id: ticket.id)

      expect(ticket.reload.status).to eq(open_status)
      expect(flash[:alert]).to be_present
    end

    it "closes one ticket and links it to its twin" do
      ticket, twin = open_tickets(2)
      create(:ticket_status, :done, organization: org, code: "closed", position: 4)
      sign_in(owner)

      post tidy_duplicates_member_tickets_path(ticket_id: ticket.id, twin_id: twin.id)

      expect(ticket.reload.status.code).to eq("closed")
      expect(twin.reload.status).to eq(open_status)
      expect(Connections::TicketLink.involving(ticket).sole).to have_attributes(related_id: twin.id, kind: "duplicate")
    end
  end

  describe "POST /member/tickets/tidy/changes/:id/undo" do
    it "puts the tickets back for the author, once, and the button goes away" do
      tickets = merged_tickets(5)
      action = bulk_close(owner, tickets).tap { |record| record.update_columns(created_at: 2.hours.ago) }

      post tidy_undo_member_tickets_path(action)

      expect(statuses_of(tickets)).to all(eq(open_status))
      follow_redirect!
      expect(response.body).not_to include("data-test=\"tidy-undo-button-#{action.id}\"")

      post tidy_undo_member_tickets_path(action)
      expect(flash[:alert]).to eq(I18n.t("member.tickets.tidy.errors.already_undone"))
    end

    it "shows no button to a colleague and refuses the request" do
      tickets = merged_tickets(3)
      action = bulk_close(owner, tickets)
      sign_in(colleague)

      get tidy_member_tickets_path
      expect(response.body).not_to include("data-test=\"tidy-undo-button-#{action.id}\"")

      post tidy_undo_member_tickets_path(action)

      expect(flash[:alert]).to eq(I18n.t("member.tickets.tidy.errors.not_author"))
      expect(statuses_of(tickets)).to all(eq(resolved))
    end

    it "refuses a change made 25 hours ago, explaining the 24-hour limit" do
      tickets = merged_tickets(3)
      action = bulk_close(owner, tickets).tap { |record| record.update_columns(created_at: 25.hours.ago) }

      post tidy_undo_member_tickets_path(action)

      expect(flash[:alert]).to eq(I18n.t("member.tickets.tidy.errors.expired", hours: 24))
      expect(statuses_of(tickets)).to all(eq(resolved))
    end
  end
end
