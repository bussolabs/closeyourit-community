# frozen_string_literal: true

require "rails_helper"

# CYRA-1135 — the Changes tab: the delivered code from GitHub, and notes on its lines that reach the
# machine on the next round.
RSpec.describe "Member::Tickets — notes on delivered lines", type: :request do
  let(:org) { create(:organization) }
  let(:owner) { create(:account) }
  let(:member) { create(:account) }
  let(:project) { create(:project, organization: org) }
  let!(:repository) { create(:github_repository, project:, full_name: "acme/api") }
  let(:ticket) { create(:ticket, organization: org, project:, with_agent_workflow: true) }
  let(:workflow) { ticket.agent_workflow }
  let(:sha) { "d" * 40 }
  let(:client) { instance_double(Github::Client) }
  # Not `patch`: that name would hide the request helper used below to edit a note.
  let(:diff) { "@@ -0,0 +1,10 @@\n" + (1..10).map { |n| "+line #{n}" }.join("\n") }

  before do
    create(:membership, account: owner, organization: org, role: :owner)
    create(:membership, account: member, organization: org, role: :member)
    create(:project_membership, account: member, project: project)
    allow(Github::Client).to receive(:new).and_return(client)
    allow(client).to receive(:pull_request_files).and_return(
      files: [ { "filename" => "app/widget.rb", "status" => "added", "additions" => 10, "deletions" => 0, "patch" => diff } ],
      truncated: false
    )
  end

  def sign_in(account)
    post login_path, params: { email: account.email, password: "Secret123!" }
  end

  def deliver!(head_sha = sha, number: 7)
    create(:agent_delivery_candidate, :verified_passing, workflow:, organization: org, repository:,
                                                         repository_full_name: "acme/api", number:, head_sha:)
  end

  def page = Nokogiri::HTML(response.body)

  describe "the tab" do
    # AC-11: machines work on the ticket but delivered nothing yet — the tab says so.
    it "says nothing was delivered yet before the first delivery" do
      sign_in(owner)

      get member_ticket_path(ticket, tab: "changes")

      expect(page.at_css('[data-test="ticket-tab-changes"]')).to be_present
      expect(page.at_css('[data-test="ticket-changes-none"]').text.strip).to eq(I18n.t("member.tickets.changes.no_delivery"))
      expect(client).not_to have_received(:pull_request_files)
    end

    it "does not exist on a ticket no machine works on" do
      plain = create(:ticket, organization: org, project:)
      sign_in(owner)

      get member_ticket_path(plain, tab: "changes")

      expect(response.body).not_to include('data-test="ticket-tab-changes"')
      expect(response.body).not_to include('data-test="ticket-changes"')
    end

    # The tab shows source code: a customer who follows the ticket neither sees it nor makes the page ask GitHub.
    it "is not there for a customer, and the code is not read for them" do
      customer = create(:account)
      create(:membership, account: customer, organization: org, role: :customer)
      create(:project_membership, account: customer, project:)
      deliver!
      create(:ticket_review_note, ticket:, author: owner, path: "app/widget.rb", head_sha: sha)
      sign_in(customer)

      get member_ticket_path(ticket, tab: "changes")

      expect(response.body).not_to include('data-test="ticket-tab-changes"')
      expect(response.body).not_to include('data-test="ticket-changes"')
      expect(client).not_to have_received(:pull_request_files)
    end

    # AC-4: a note on one line and one on three lines, each next to its own range.
    it "shows a note on one line and one on a group of three lines with their ranges" do
      deliver!
      create(:ticket_review_note, ticket:, author: owner, path: "app/widget.rb", start_line: 2, end_line: 2, head_sha: sha)
      create(:ticket_review_note, ticket:, author: owner, path: "app/widget.rb", start_line: 5, end_line: 7, head_sha: sha)
      sign_in(owner)

      get member_ticket_path(ticket, tab: "changes")

      ranges = page.css('[data-test="ticket-changes-file"] [data-test="ticket-review-note-range"]').map { |node| node.text.strip }
      expect(ranges).to eq([ I18n.t("member.tickets.changes.range_one", line: 2),
                             I18n.t("member.tickets.changes.range_many", from: 5, to: 7) ])
    end

    # AC-13: GitHub gives no lines for a file too large — a warning on it, and its notes stay visible.
    it "warns on a file without lines and keeps its notes visible" do
      allow(client).to receive(:pull_request_files).and_return(
        files: [ { "filename" => "db/huge.sql", "status" => "modified", "additions" => 9000, "deletions" => 0 } ],
        truncated: false
      )
      deliver!
      create(:ticket_review_note, ticket:, author: owner, path: "db/huge.sql", start_line: 12, end_line: 12, head_sha: sha)
      sign_in(owner)

      get member_ticket_path(ticket, tab: "changes")

      expect(page.at_css('[data-test="ticket-changes-file-omitted"]')).to be_present
      expect(page.at_css('[data-test="ticket-review-note-body"]')).to be_present
    end

    # AC-6: a sent note and one to send read differently.
    it "labels a sent note and a note to send differently" do
      deliver!
      create(:ticket_review_note, ticket:, author: owner, path: "app/widget.rb", start_line: 2, end_line: 2, head_sha: sha)
      create(:ticket_review_note, ticket:, author: owner, path: "app/widget.rb", start_line: 4, end_line: 4, head_sha: sha)
        .update_columns(sent_at: 1.hour.ago)
      sign_in(owner)

      get member_ticket_path(ticket, tab: "changes")

      expect(page.css('[data-test="ticket-review-note-pending"]').size).to eq(1)
      expect(page.css('[data-test="ticket-review-note-sent"]').size).to eq(1)
    end

    it "shows the delivered lines, added ones marked as added" do
      deliver!
      sign_in(owner)

      get member_ticket_path(ticket, tab: "changes")

      expect(page.at_css('[data-test="ticket-tab-changes"]')).to be_present
      expect(page.at_css('[data-test="ticket-changes-file-path"]').text).to eq("app/widget.rb")
      expect(page.css('[data-test="ticket-changes-line-add"]').size).to eq(10)
      expect(page.at_css('[data-test="ticket-changes-note-form"]')).to be_present
    end

    # Scenario 2: a note on lines 3 to 7 says so and sits next to that group.
    it "puts a note next to the last line of its group, with its range and «to send»" do
      deliver!
      create(:ticket_review_note, ticket:, author: owner, path: "app/widget.rb", start_line: 3, end_line: 7, head_sha: sha)
      sign_in(owner)

      get member_ticket_path(ticket, tab: "changes")

      note = page.at_css('[data-test="ticket-changes-file"] [data-test="ticket-review-note"]')
      expect(note.at_css('[data-test="ticket-review-note-range"]').text)
        .to eq(I18n.t("member.tickets.changes.range_many", from: 3, to: 7))
      expect(note.at_css('[data-test="ticket-review-note-pending"]')).to be_present
      expect(page.at_css('[data-test="ticket-changes-loose-notes"]')).to be_nil
    end

    # Scenario 7: GitHub does not answer — a warning instead of the lines, the notes stay.
    it "warns when GitHub does not answer and keeps the notes visible" do
      deliver!
      create(:ticket_review_note, ticket:, author: owner, path: "app/widget.rb", head_sha: sha)
      allow(client).to receive(:pull_request_files).and_raise(Github::Client::Error.new("down", code: "R502-GITHUB-001"))
      sign_in(owner)

      get member_ticket_path(ticket, tab: "changes")

      expect(response).to have_http_status(:ok)
      expect(page.at_css('[data-test="ticket-changes-unavailable"]')).to be_present
      expect(page.at_css('[data-test="ticket-changes-loose-notes"] [data-test="ticket-review-note"]')).to be_present
    end

    # Scenario 8: a note on the previous delivery says so and does not disappear.
    it "labels a note written on an earlier delivery and keeps it" do
      deliver!("e" * 40, number: 6)
      create(:ticket_review_note, ticket:, author: owner, path: "app/widget.rb", head_sha: "e" * 40)
      workflow.update!(review_candidate: deliver!)
      sign_in(owner)

      get member_ticket_path(ticket, tab: "changes")

      expect(page.at_css('[data-test="ticket-changes-loose-notes"] [data-test="ticket-review-note-outdated"]')).to be_present
    end

    # Scenario 6: who sees the ticket but cannot edit it reads the notes and writes none.
    it "shows the notes without the note box to who cannot edit the ticket" do
      deliver!
      create(:ticket_review_note, ticket:, author: owner, path: "app/widget.rb", head_sha: sha)
      sign_in(member)

      get member_ticket_path(ticket, tab: "changes")

      expect(page.at_css('[data-test="ticket-review-note"]')).to be_present
      expect(page.at_css('[data-test="ticket-changes-note-form"]')).to be_nil
      expect(page.at_css('[data-test="ticket-review-note-delete"]')).to be_nil
    end
  end

  describe "the rejection dialog" do
    let(:in_review) { create(:ticket_status, :in_review, organization: org, position: 2) }
    let(:ticket) { create(:ticket, organization: org, project:, status: in_review, with_agent_workflow: true) }

    it "says how many line notes go out with the reason" do
      create(:ticket_status, :in_progress, organization: org, position: 1)
      deliver!
      # Bulk fixture: each note checks its author's membership on its own — setup, not a request N+1.
      allow_n_plus_one { create_list(:ticket_review_note, 2, ticket:, author: owner, head_sha: sha) }
      sign_in(owner)

      get member_ticket_path(ticket)

      expect(page.at_css('[data-test="ticket-review-reject-notes"]').text)
        .to include(I18n.t("member.tickets.review.reject_notes", count: 2))
    end
  end

  describe "writing notes" do
    # Scenario 1: a click on a line writes a note attached to it, to send.
    it "saves a note on one line with the code version of the delivery" do
      deliver!
      sign_in(owner)

      expect {
        post member_ticket_review_notes_path(ticket),
             params: { path: "app/widget.rb", start_line: 4, end_line: 4, body: "Use a constant here." }
      }.to change(Ticketing::ReviewNote, :count).by(1)

      note = Ticketing::ReviewNote.last
      expect([ note.path, note.start_line, note.end_line, note.head_sha ]).to eq([ "app/widget.rb", 4, 4, sha ])
      expect(note).not_to be_sent
      expect(response).to redirect_to(member_ticket_path(ticket, tab: "changes", anchor: "review-note-#{note.id}"))
    end

    it "stores a range picked bottom to top in order" do
      deliver!
      sign_in(owner)

      post member_ticket_review_notes_path(ticket), params: { path: "app/widget.rb", start_line: 7, end_line: 3, body: "Split this." }

      expect(Ticketing::ReviewNote.last.slice(:start_line, :end_line)).to eq("start_line" => 3, "end_line" => 7)
    end

    it "refuses an empty note with the reason" do
      deliver!
      sign_in(owner)

      expect {
        post member_ticket_review_notes_path(ticket), params: { path: "app/widget.rb", start_line: 1, body: " " }
      }.not_to change(Ticketing::ReviewNote, :count)
      expect(flash[:alert]).to be_present
    end

    it "refuses a note when nothing was delivered" do
      sign_in(owner)

      post member_ticket_review_notes_path(ticket), params: { path: "app/widget.rb", start_line: 1, body: "Hi" }

      expect(flash[:alert]).to eq(I18n.t("member.tickets.changes.errors.no_delivery"))
    end

    # Scenario 4: an edited note goes back to «to send».
    it "puts an edited sent note back among the unsent" do
      deliver!
      note = create(:ticket_review_note, ticket:, author: owner, head_sha: sha)
      note.update_columns(sent_at: 1.hour.ago)
      sign_in(owner)

      patch member_ticket_review_note_path(ticket, note), params: { body: "Better: extract a method." }

      expect(note.reload.body).to eq("Better: extract a method.")
      expect(note).not_to be_sent
    end

    it "deletes a note" do
      deliver!
      note = create(:ticket_review_note, ticket:, author: owner, head_sha: sha)
      sign_in(owner)

      expect { delete member_ticket_review_note_path(ticket, note) }.to change(Ticketing::ReviewNote, :count).by(-1)
    end

    # Scenario 6 and DOD-5: a direct attempt without the rejection permission is refused.
    it "refuses writing, editing and deleting without the permission to edit the ticket" do
      deliver!
      note = create(:ticket_review_note, ticket:, author: owner, head_sha: sha)
      sign_in(member)

      post member_ticket_review_notes_path(ticket), params: { path: "app/widget.rb", start_line: 1, body: "Hi" }
      expect(response).to redirect_to(root_path)
      patch member_ticket_review_note_path(ticket, note), params: { body: "Changed" }
      delete member_ticket_review_note_path(ticket, note)

      expect(Ticketing::ReviewNote.count).to eq(1)
      expect(note.reload.body).not_to eq("Changed")
    end

    it "refuses a customer even with the permission to edit the ticket" do
      deliver!
      customer = create(:account)
      create(:membership, account: customer, organization: org, role: :customer)
      create(:project_membership, account: customer, project:)
      create(:account_permission, organization: org, account: customer, permission_key: "tickets.edit")
      # The permission is really there: what refuses the customer is the internal-member gate, not this one.
      expect(Authorization::Resolver.new(account: customer, organization: org).can?("tickets.edit", scope: project))
        .to be(true)
      sign_in(customer)

      expect {
        post member_ticket_review_notes_path(ticket), params: { path: "app/widget.rb", start_line: 1, body: "Hi" }
      }.not_to change(Ticketing::ReviewNote, :count)
      expect(response).to have_http_status(:not_found)
    end

    it "does not reach a note of another ticket" do
      deliver!
      other = create(:ticket_review_note, ticket: create(:ticket, organization: org, project:), author: owner)
      sign_in(owner)

      delete member_ticket_review_note_path(ticket, other)

      expect(response).to have_http_status(:not_found)
      expect(other.reload).to be_persisted
    end
  end
end
