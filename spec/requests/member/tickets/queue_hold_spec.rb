# frozen_string_literal: true

require "rails_helper"

# CYRA-1391 — the ticket page says which queue filter holds an allowed ticket the machines are not offered.
RSpec.describe "Member ticket queue hold", type: :request do
  let(:organization) { create(:organization) }
  let(:project) { create(:project, organization:) }
  let(:owner) { create(:account).tap { |account| create(:membership, account:, organization:, role: :owner) } }
  let(:ticket) { create(:ticket, :agent_workable, organization:, project:, with_agent_workflow: true) }

  before { post login_path, params: { email: owner.email, password: "Secret123!" } }

  def hold_box = Nokogiri::HTML(response.body).at_css("[data-test='agent-eligibility-queue-hold']")

  it "says no machine works on the project" do
    get member_ticket_path(ticket)

    expect(hold_box.text.strip).to eq(I18n.t("member.tickets.agent_eligibility.queue_hold.no_machine"))
  end

  it "shows nothing on a ticket that is not allowed" do
    ticket.update_columns(agent_eligibility: Ticketing::Ticket.agent_eligibilities[:pending])

    get member_ticket_path(ticket)

    expect(hold_box).to be_nil
  end
end
