# frozen_string_literal: true

require "rails_helper"

# CYRA-1474 — the panel moves from the check to the questions on the open page, and an answer is one click.
RSpec.describe "Request intake flow", :js, type: :system do
  let(:org) { create(:organization) }
  let(:project) { create(:project, organization: org, auto_go_ahead_enabled: true) }
  let(:owner) { create(:account).tap { |account| create(:membership, account:, organization: org, role: :owner) } }
  let(:ticket) { create(:ticket, project:, origin: "form", reporter: owner, created_by: owner) }

  it "shows the questions without a manual reload and takes the proposed answer" do
    create(:github_repository, project:)
    sign_in_as(owner)
    visit member_ticket_path(ticket)
    expect_test "ticket-intake-checking"

    question = create(:ticket_question, ticket:, author: owner, origin: :agent, blocking: true, body: "Which amount?",
                                        options: [ { "label" => "Net", "recommended" => true }, { "label" => "Gross" } ])
    page.execute_script("document.dispatchEvent(new CustomEvent('live-frame:stale'))")
    expect(page).to have_css("[data-test='ticket-intake-questions']", text: "Which amount?")

    click_on_test "ticket-question-choice-#{question.id}-1"
    expect(page).to have_no_css("[data-test='ticket-intake-questions']")
    expect(question.reload.resolved_answer.body).to include("Net")
  end
end
