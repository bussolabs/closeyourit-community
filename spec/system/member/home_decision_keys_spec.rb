# frozen_string_literal: true

require "rails_helper"

# CYRA-862 — in home si decide anche da tastiera: a approva, r apre il rifiuto, s salta, d rimanda.
RSpec.describe "Member home — tasti della decisione", type: :system do
  let(:org) { create(:organization, name: "Demo Org") }
  let(:owner) { create(:account, name: "Olivia") }
  let(:project) { create(:project, organization: org) }
  let(:in_review) { create(:ticket_status, :in_review, organization: org) }

  before do
    create(:membership, account: owner, organization: org, role: :owner)
    create(:ticket_status, :done, organization: org)
  end

  def sign_in_as(account)
    visit login_path
    fill_test "login-email", with: account.email
    fill_test "login-password", with: "Secret123!"
    click_on_test "login-submit"
    expect(page).to have_no_css("[data-test='login-submit']", wait: 8)
  end

  def review_card(title:, since:)
    create(:ticket, organization: org, project:, status: in_review, reviewer: owner, title:)
      .tap { |ticket| ticket.update_column(:updated_at, since) }
  end

  context "aiuto da tastiera (markup)" do
    before { driven_by(:rack_test) }

    it "mounts the keys on the card and lists them in the help" do
      review_card(title: "First review", since: 2.days.ago)
      sign_in_as(owner)

      visit root_path

      wrapper = find("[data-controller~='decision-keys']")
      docs = JSON.parse(wrapper["data-keyboard-doc"])
      expect(docs.map { |doc| doc["keys"] }).to eq(%w[a r s d])
    end
  end

  context "comportamento (browser reale)", js: true do
    it "skips the card with s and shows the next one" do
      review_card(title: "First review", since: 2.days.ago)
      review_card(title: "Second review", since: 1.day.ago)
      sign_in_as(owner)

      visit root_path
      expect(page).to have_css("[data-test='decision-subject']", text: "First review")

      find("body").send_keys("s")

      expect(page).to have_css("[data-test='decision-subject']", text: "Second review")
    end

    it "approves the card in front with a" do
      ticket = review_card(title: "First review", since: 2.days.ago)
      sign_in_as(owner)

      visit root_path
      expect(page).to have_css("[data-test='decision-subject']", text: "First review")

      find("body").send_keys("a")

      expect(page).to have_no_css("[data-test='decision-subject']", text: "First review")
      expect(ticket.reload.status.category).to eq("done")
    end

    it "opens the reason of a rejection with r, and sends nothing" do
      review_card(title: "First review", since: 2.days.ago)
      sign_in_as(owner)

      visit root_path
      find("body").send_keys("r")

      expect(page).to have_css("[data-test='approvals-reject-reason']:focus")
      expect(page).to have_css("[data-test='decision-subject']", text: "First review")
    end

    it "ignores the keys while the note is being written" do
      review_card(title: "First review", since: 2.days.ago)
      sign_in_as(owner)

      visit root_path
      find("[data-test='approvals-note'] summary").click
      find("[data-test='approvals-approve-note']").send_keys("sad")

      expect(page).to have_css("[data-test='decision-subject']", text: "First review")
      expect(find("[data-test='approvals-approve-note']").value).to eq("sad")
    end
  end
end
