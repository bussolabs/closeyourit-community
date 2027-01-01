# frozen_string_literal: true

require "rails_helper"

# CYRA-1512 — two filters about the machines left the ticket list and board. Links and saved views that still
# carry them open the whole list: never an error, never an empty page.
RSpec.describe "Member::Tickets — retired filters", type: :request do
  let(:org) { create(:organization) }
  let(:project) { create(:project, organization: org) }
  let(:owner) { create(:account) }
  let(:retired) { { "agent_eligibility" => [ "blocked" ], "workflow" => "active" } }
  let!(:ticket) { create(:ticket, organization: org, project:) }

  before do
    create(:membership, account: owner, organization: org, role: :owner)
    post login_path, params: { email: owner.email, password: "Secret123!" }
  end

  { "list" => :list_member_tickets_path, "board" => :member_tickets_path }.each do |view, path|
    it "ignores them in a link to the #{view}" do
      get public_send(path, retired)

      expect(response).to have_http_status(:ok)
      expect(response.body).to include(member_ticket_path(ticket))
    end

    it "offers neither them nor the signs about the agents on the #{view}" do
      get public_send(path)

      expect(response.body).to include(member_ticket_path(ticket))
      expect(response.body).not_to include("filter-agent-eligibility")
      expect(response.body).not_to include("filter-workflow")
      expect(response.body).not_to include("ticket-agent-indicator")
      expect(response.body).not_to include("tickets-agent-legend")
      expect(response.body).not_to include("tickets-count-pending-eligibility")
    end
  end

  # "Nothing matches your filters" would send the reader to look for a filter the page no longer shows.
  it "does not blame them for an empty list" do
    ticket.destroy!

    get list_member_tickets_path(retired)

    page = Nokogiri::HTML(response.body)
    expect(page.at_css('[data-test="tickets-empty"]')).to be_present
    expect(page.at_css('[data-test="tickets-no-results"]')).to be_nil
  end

  it "keeps a saved view that carries them, and drops them at its next change" do
    view = create(:saved_view, name: "Open bugs", account: owner, organization: org, resource_type: "tickets",
                               filters: { "kind" => [ "bug" ] })
    view.update_columns(filters: { "kind" => [ "bug" ] }.merge(retired))

    get list_member_tickets_path

    expect(response).to have_http_status(:ok)
    expect(response.body).to include("Open bugs")
    expect(view.tap { |saved| saved.update!(name: "Bugs only") }.filters).to eq("kind" => [ "bug" ])
  end
end
