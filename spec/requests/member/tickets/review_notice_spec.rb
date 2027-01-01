# frozen_string_literal: true

require "rails_helper"

# The review decision is a floating notice, not a full-width band above the tabs. It is always
# reachable while the ticket is in review: before anyone told what was done, and after the person
# closed the notice for good.
RSpec.describe "Member ticket review notice", type: :request do
  let(:organization) { create(:organization) }
  let(:project) { create(:project, organization:) }
  let(:review_status) { create(:ticket_status, organization:, review_gate: true) }
  let(:ticket) { create(:ticket, organization:, project:, status: review_status) }
  let(:owner) { create(:account) }

  before do
    create(:membership, :owner, organization:, account: owner)
    post login_path, params: { email: owner.email, password: "Secret123!" }
  end

  def page_html
    get member_ticket_path(ticket)
    Nokogiri::HTML(response.body)
  end

  describe "once the work is told" do
    before { create(:ticket_report, ticket:, organization:, body: "Done and verified.") }

    it "is a floating notice, not a band in the content" do
      notice = page_html.at_css("aside[data-test='ticket-decision-banner']")

      expect(notice).to be_present
      expect(notice["data-controller"]).to eq("ui--floating-notice")
      expect(notice["class"]).to include("bg-emerald-50")
    end

    it "carries both decisions and the way to what was done" do
      notice = page_html.at_css("[data-test='ticket-decision-banner']")

      expect(notice.at_css("[data-test='ticket-review-approve']")).to be_present
      expect(notice.at_css("[data-test='ticket-review-reject']")).to be_present
      expect(notice.at_css("[data-test='ticket-decision-see']")["href"]).to include("tab=report")
    end
  end

  it "offers both decisions even with no report and no comment, and says that nobody told the work yet" do
    notice = page_html.at_css("[data-test='ticket-decision-banner']")

    expect(notice.at_css("[data-test='ticket-review-approve']")).to be_present
    expect(notice.at_css("[data-test='ticket-review-reject']")).to be_present
    expect(notice.text).to include(I18n.t("member.tickets.review.nothing_title"))
    expect(notice.at_css("[data-test='ticket-decision-see']")).to be_nil
  end

  it "points to the code when only a pull request tells the work" do
    create(:github_pull_request, ticket:, repository: create(:github_repository, project:))

    expect(page_html.at_css("[data-test='ticket-decision-see']")["href"]).to include("tab=changes")
  end

  # Closing the notice is saved on the account and never undone: the decision moves to the page header.
  it "keeps both decisions in the page header after the person closed the notice" do
    expect(page_html.css("[data-test='ticket-review-approve']").size).to eq(1)

    post member_dismissed_notices_path, params: { key: "ticket_review:#{ticket.id}" }
    html = page_html

    expect(html.at_css("[data-test='ticket-decision-banner']")).to be_nil
    expect(html.css("header [data-test='ticket-review-approve']").size).to eq(1)
    expect(html.css("header [data-test='ticket-review-reject']").size).to eq(1)
  end

  it "offers no decision to who cannot edit the ticket" do
    reader = create(:account)
    create(:membership, organization:, account: reader, role: :member)
    create(:project_membership, project:, account: reader)
    delete logout_path
    post login_path, params: { email: reader.email, password: "Secret123!" }

    html = page_html

    expect(html.at_css("[data-test='ticket-review-approve']")).to be_nil
    expect(html.at_css("[data-test='ticket-review-reject']")).to be_nil
  end
end
