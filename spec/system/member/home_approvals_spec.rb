# frozen_string_literal: true

require "rails_helper"

RSpec.describe "Plancia delle approvazioni", type: :system do
  before { driven_by(:rack_test) }

  let(:org) { create(:organization, name: "Demo Org") }
  let(:owner) { create(:account, name: "Olivia") }
  let(:project) { create(:project, organization: org) }
  let(:review_status) { create(:ticket_status, :in_review, organization: org) }

  before do
    create(:membership, account: owner, organization: org, role: :owner)
  end

  def sign_in_as(account)
    visit login_path
    fill_test "login-email", with: account.email
    fill_test "login-password", with: "Secret123!"
    click_on_test "login-submit"
  end

  # I box "Respingi" e "Chiedi precisazioni" vivono in un <details> chiuso: senza JS il contenuto
  # c'è nel DOM ma Capybara non lo considera visibile. Si compila e si invia col visible: :all —
  # è esattamente ciò che fa un browser dopo aver aperto il pannello.
  def fill_hidden(tag, with:)
    find("[data-test='#{tag}']", visible: :all).set(with)
  end

  def click_hidden(tag)
    find("[data-test='#{tag}']", visible: :all).click
  end

  def review_ticket(**attributes)
    create(:ticket, organization: org, project:,
                    status: review_status, reviewer: owner, **attributes)
  end

  def secret_request
    create(:secret_change_request, organization: org, project:, requested_by: create(:account), name: "STRIPE_KEY")
  end

  it "dice che non c'è niente da decidere quando la coda è vuota" do
    sign_in_as(owner)
    visit member_home_approvals_path

    expect_test "approvals-empty"
  end

  # CYRA-592 — la plancia mostra tutto e non apre niente da sola: si sceglie la riga su cui agire.
  it "elenca le lavorazioni e apre quella che si sceglie" do
    vecchio = review_ticket(title: "Il più fermo")
    vecchio.update_column(:updated_at, 1.year.ago)
    review_ticket(title: "Arrivato ora")

    sign_in_as(owner)
    visit member_home_approvals_path

    expect(all("[data-test='approvals-board-row']").size).to eq(2)
    expect(page).to have_no_css("[data-test='approvals-detail']")

    all("[data-test='approvals-board-decide']").last.click

    within_test("approvals-detail") { expect(page).to have_content("Arrivato ora") }
  end

  it "accettare con una nota chiude la card e apre da sola la successiva" do
    create(:ticket_status, :done, organization: org)
    prima = review_ticket(title: "Prima")
    prima.update_column(:updated_at, 1.year.ago)
    review_ticket(title: "Seconda")

    sign_in_as(owner)
    visit member_home_approvals_path(item: "review:#{prima.id}")
    fill_test "approvals-approve-note", with: "Occhio al deploy"
    click_on_test "approvals-approve"

    within_test("approvals-detail") { expect(page).to have_content("Seconda") }
    expect(prima.reload.status.category).to eq("done")
    expect(prima.comments.pluck(:body)).to include("Occhio al deploy")
  end

  it "respingere pretende il motivo e riporta il ticket in lavorazione" do
    create(:ticket_status, :in_progress, organization: org)
    ticket = review_ticket(title: "Da respingere")

    sign_in_as(owner)
    visit member_home_approvals_path(item: "review:#{ticket.id}")
    fill_hidden "approvals-reject-reason", with: "Non passa i test"
    click_hidden "approvals-reject-submit"

    expect(ticket.reload.status.category).to eq("in_progress")
    expect_test "approvals-empty"
  end

  # CYRA-592 — chiesta una precisazione, la riga resta in elenco e lo dice nella colonna «Stato»:
  # niente più badge in più accanto al titolo, che era la stessa cosa scritta due volte.
  it "chiedere precisazioni lascia la riga in elenco, segnata in attesa di risposta" do
    ticket = review_ticket(title: "Da chiarire")

    sign_in_as(owner)
    visit member_home_approvals_path(item: "review:#{ticket.id}")
    fill_hidden "approvals-ask-text", with: "E il rollback?"
    click_hidden "approvals-ask-submit"

    within_test("approvals-board-state") do
      expect(page).to have_content(I18n.t("member.approvals.filters.waiting"))
    end
    expect(ticket.reload.status.review_gate?).to be(true)
    expect(ticket.comments.pluck(:body)).to include("E il rollback?")
  end

  # CYRA-284 — more than one card at a time. The bar is [hidden] until the JS shows it: without a browser it is
  # in the DOM but not "visible", so it is pressed with visible: :all, as a browser does after the first tick.
  it "approves in bulk the ticked cards and leaves the others in the queue" do
    create(:ticket_status, :done, organization: org)
    first = review_ticket(title: "First")
    first.update_column(:updated_at, 1.year.ago)
    second = review_ticket(title: "Second")
    left_out = review_ticket(title: "Left out")

    sign_in_as(owner)
    visit member_home_approvals_path

    fill_test "approvals-select-review:#{first.id}", with: true
    fill_test "approvals-select-review:#{second.id}", with: true
    click_hidden "approvals-bulk-approve"

    expect(first.reload.status.category).to eq("done")
    expect(second.reload.status.category).to eq("done")
    expect(left_out.reload.status.review_gate?).to be(true)
    expect(page).to have_content("Left out")
  end

  # CYRA-290 — the whole round of the filter: choose a state and stay inside it while deciding.
  it "keeps the chosen state in the list and in the menu after a decision" do
    create(:ticket_status, :done, organization: org)
    ticket = review_ticket(title: "To review")
    secret_request

    sign_in_as(owner)
    # CYRA-651 — the state is chosen from the menu of the filter bar, which needs JS: here the link is already
    # filtered.
    visit member_home_approvals_path(state: "review")
    expect(find("select[data-test='approvals-filter-state']").value).to eq("review")

    expect(all("[data-test='approvals-board-row']").size).to eq(1)
    click_on_test "approvals-board-decide"
    within_test("approvals-detail") { expect(page).to have_content("To review") }

    click_on_test "approvals-approve"

    # The filter is still on: the list is empty because that state is, and the secret change stays out.
    expect(ticket.reload.status.category).to eq("done")
    expect(page).to have_current_path(member_home_approvals_path(state: "review"))
    expect_test "approvals-board-empty"

    # CYRA-1194 — the notice says what the filter hides, and one click clears it for good.
    within_test("approvals-board-empty") do
      expect(page).to have_content(I18n.t("member.approvals.filters.hidden.awaiting", count: 1))
    end
    click_on_test "approvals-board-reset"
    expect(page).to have_content("STRIPE_KEY")
    visit member_home_approvals_path
    expect(page).to have_current_path(member_home_approvals_path)
    expect(page).to have_content("STRIPE_KEY")
  end

  it "approves in bulk with a state chosen and comes back to the same state" do
    create(:ticket_status, :done, organization: org)
    first = review_ticket(title: "First")
    first.update_column(:updated_at, 1.year.ago)
    second = review_ticket(title: "Second")
    request = secret_request

    sign_in_as(owner)
    visit member_home_approvals_path(state: "review")

    fill_test "approvals-select-review:#{first.id}", with: true
    fill_test "approvals-select-review:#{second.id}", with: true
    click_hidden "approvals-bulk-approve"

    expect(page).to have_current_path(member_home_approvals_path(state: "review"))
    expect(first.reload.status.category).to eq("done")
    expect(second.reload.status.category).to eq("done")
    # The secret change was out of the filter: approving in bulk did not touch it.
    expect(request.reload).to be_pending
  end

  it "si raggiunge dalla voce di menu" do
    review_ticket(title: "Qualcosa da decidere")

    sign_in_as(owner)
    click_on_test "member-nav-approvals"

    expect(page).to have_current_path(member_home_approvals_path)
    expect_test "approvals-board"
  end
end
