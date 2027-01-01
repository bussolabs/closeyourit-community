# frozen_string_literal: true

require "rails_helper"

# CYRA-1135 — the Changes tab: the code of the ticket's own pull request, read from GitHub.
RSpec.describe "Member::Tickets — the Changes tab", type: :request do
  let(:org) { create(:organization) }
  let(:owner) { create(:account) }
  let(:project) { create(:project, organization: org) }
  let!(:repository) { create(:github_repository, project:, full_name: "acme/api") }
  let(:ticket) { create(:ticket, organization: org, project:) }
  let(:client) { instance_double(Github::Client) }
  let(:diff) { "@@ -0,0 +1,10 @@\n" + (1..10).map { |n| "+line #{n}" }.join("\n") }

  before do
    create(:membership, account: owner, organization: org, role: :owner)
    allow(Github::Client).to receive(:new).and_return(client)
    allow(client).to receive(:pull_request_files).and_return(
      files: [ { "filename" => "app/widget.rb", "status" => "added", "additions" => 10, "deletions" => 0, "patch" => diff } ],
      truncated: false
    )
  end

  def sign_in(account)
    post login_path, params: { email: account.email, password: "Secret123!" }
  end

  def pull_request!(number: 7, **attributes)
    create(:github_pull_request, repository:, ticket:, number:, head_sha: "d" * 40,
                                 html_url: "https://github.com/acme/api/pull/#{number}", **attributes)
  end

  def page = Nokogiri::HTML(response.body)

  it "shows the changed lines, the added ones marked as added" do
    pull_request!
    sign_in(owner)

    get member_ticket_path(ticket, tab: "changes")

    expect(page.at_css('[data-test="ticket-tab-changes"]')).to be_present
    expect(page.at_css('[data-test="ticket-changes-file-path"]').text).to eq("app/widget.rb")
    expect(page.css('[data-test="ticket-changes-line-add"]').size).to eq(10)
    expect(page.at_css('[data-test="ticket-changes-pull-request"] a')["href"]).to eq("https://github.com/acme/api/pull/7/files")
  end

  it "offers the tab from the others without asking GitHub" do
    pull_request!
    sign_in(owner)

    get member_ticket_path(ticket)

    expect(page.at_css('[data-test="ticket-tab-changes"]')).to be_present
    expect(client).not_to have_received(:pull_request_files)
  end

  it "does not exist on a ticket without a pull request: its address opens the detail" do
    sign_in(owner)

    get member_ticket_path(ticket, tab: "changes")

    expect(page.at_css('[data-test="ticket-tab-changes"]')).to be_nil
    expect(page.at_css('[data-test="ticket-changes"]')).to be_nil
    expect(page.at_css('[data-test="ticket-details"]')).to be_present
  end

  # It shows source code: a customer who follows the ticket neither sees it nor makes the page ask GitHub.
  it "is not there for a customer, and the code is not read for them" do
    customer = create(:account)
    create(:membership, account: customer, organization: org, role: :customer)
    create(:project_membership, account: customer, project:)
    pull_request!
    sign_in(customer)

    get member_ticket_path(ticket, tab: "changes")

    expect(response).to have_http_status(:ok)
    expect(page.at_css('[data-test="ticket-tab-changes"]')).to be_nil
    expect(page.at_css('[data-test="ticket-changes"]')).to be_nil
    expect(response.body).not_to include("app/widget.rb")
    expect(client).not_to have_received(:pull_request_files)
  end

  describe "with more than one pull request" do
    it "shows the open one, even when a newer one is already closed" do
      pull_request!(number: 7, state: :open, created_at: 2.days.ago)
      pull_request!(number: 8, state: :merged, created_at: 1.day.ago)
      sign_in(owner)

      get member_ticket_path(ticket, tab: "changes")

      expect(client).to have_received(:pull_request_files).with(anything, "acme/api", 7, any_args)
    end

    it "shows the newest one when none is open" do
      pull_request!(number: 7, state: :merged, created_at: 1.day.ago)
      pull_request!(number: 6, state: :closed, created_at: 2.days.ago)
      sign_in(owner)

      get member_ticket_path(ticket, tab: "changes")

      expect(client).to have_received(:pull_request_files).with(anything, "acme/api", 7, any_args)
    end
  end

  # GitHub gives no lines for a file too large: a warning on it.
  it "warns on a file without lines" do
    allow(client).to receive(:pull_request_files).and_return(
      files: [ { "filename" => "db/huge.sql", "status" => "modified", "additions" => 9000, "deletions" => 0 } ],
      truncated: true
    )
    pull_request!
    sign_in(owner)

    get member_ticket_path(ticket, tab: "changes")

    expect(page.at_css('[data-test="ticket-changes-file-omitted"]')).to be_present
    expect(page.at_css('[data-test="ticket-changes-truncated"] a')["href"]).to eq("https://github.com/acme/api/pull/7/files")
  end

  it "says so when GitHub does not answer, with the way to read the code there" do
    pull_request!
    allow(client).to receive(:pull_request_files).and_raise(Github::Client::Error.new("down", code: "R502-GITHUB-001"))
    sign_in(owner)

    get member_ticket_path(ticket, tab: "changes")

    expect(response).to have_http_status(:ok)
    notice = page.at_css('[data-test="ticket-changes-unavailable"]')
    expect(notice.text).to include(I18n.t("member.tickets.changes.errors.unreachable"))
    expect(notice.at_css("a")["href"]).to eq("https://github.com/acme/api/pull/7/files")
  end
end
