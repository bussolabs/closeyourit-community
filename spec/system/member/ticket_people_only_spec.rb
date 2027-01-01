# frozen_string_literal: true

require "rails_helper"

# CYRA-1512 — from the ticket page a person keeps a ticket for people, with a reason, and opens it to everyone again.
RSpec.describe "Member ticket for people only", type: :system, js: true do
  let(:organization) { create(:organization) }
  let(:ticket) { create(:ticket, organization:, project: create(:project, organization:)) }
  let(:owner) { create(:account).tap { |account| create(:membership, account:, organization:, role: :owner) } }

  it "asks for the reason in a dialog, shows it on the page, and takes the mark away" do
    sign_in_as(owner)
    visit member_ticket_path(ticket)

    click_on_test "agent-eligibility-block"
    within_test "agent-eligibility-block-modal" do
      fill_test "agent-eligibility-block-reason", with: "It needs a phone call."
      click_on_test "agent-eligibility-block-submit"
    end

    expect_test "agent-eligibility-badge"
    expect(find("[data-test='member-ticket-agent-eligibility-reason']")).to have_text("It needs a phone call.")
    expect(ticket.reload).to be_people_only

    accept_confirm { click_on_test "agent-eligibility-allow" }

    expect(page).to have_no_css("[data-test='agent-eligibility-badge']")
    expect(ticket.reload).not_to be_people_only
  end
end
