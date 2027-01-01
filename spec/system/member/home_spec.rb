# frozen_string_literal: true

require "rails_helper"

RSpec.describe "Member home", type: :system do
  before { driven_by(:rack_test) }

  let(:org) { create(:organization, name: "Demo Org") }
  let(:owner) { create(:account, name: "Olivia") }

  before { create(:membership, account: owner, organization: org, role: :owner) }

  def sign_in_as(account)
    visit login_path
    fill_test "login-email", with: account.email
    fill_test "login-password", with: "Secret123!"
    click_on_test "login-submit"
  end

  it "dice che non aspetta niente quando non c'è nulla da decidere" do
    sign_in_as(owner)

    expect(page).to have_current_path(root_path)
    expect_test "home-empty-done"
  end

  # CYRA-658 — ONE decision, with its project above and the buttons on the right.
  it "shows one decision only, with its project and the actions" do
    project = create(:project, organization: org)
    ticket = create(:ticket, organization: org, project:, reviewer: owner, title: "Search with odd characters",
                             status: create(:ticket_status, :in_review, organization: org))

    sign_in_as(owner)

    expect(page).to have_content(ticket.code)
    expect_test "decision-columns"
    expect_test "decision-project"
    expect_test "approvals-decision"
    expect_test "decision-not-now"
  end

  # CYRA-630 — qui c'erano le decisioni della riga: due pulsanti icon-only e il motivo del rifiuto in
  # un <dialog>. Erano una delle CINQUE porte da cui si prendeva la stessa decisione, e ognuna con la
  # sua regola. Adesso la riga non decide: porta alla scheda, che è l'unico posto in cui si decide.
  describe "dal feed si arriva alla scheda, e si decide lì" do
    let!(:project) { create(:project, organization: org, name: "Storefront", key: "STR") }
    let!(:in_review) { create(:ticket_status, :in_review, organization: org, code: "in_review", position: 2) }
    let!(:ticket) { create(:ticket, organization: org, project:, status: in_review, reviewer: owner) }

    it "la riga non porta nessun pulsante di decisione" do
      sign_in_as(owner)

      # La riga c'è — l'assenza dei pulsanti è un'assenza, non una pagina vuota.
      expect(page).to have_content(ticket.code)
      expect(page).to have_no_css("[data-test='home-decision']", visible: :all)
      expect(page).to have_no_css("[data-test='home-approve']", visible: :all)
      expect(page).to have_no_css("[data-test='home-reject']", visible: :all)
      expect(page).to have_no_css("[data-test='home-reject-dialog']", visible: :all)
    end

    it "premendo la riga si apre la scheda, e lì la decisione c'è" do
      sign_in_as(owner)

      click_on_test "decision-open-full"

      expect(page).to have_current_path(member_home_approvals_item_path(kind: "review", id: ticket.id))
      expect_test "approvals-approve"
    end
  end

  it "cambia organizzazione dallo switcher" do
    org_b = create(:organization, name: "Org B")
    create(:membership, account: owner, organization: org_b, role: :member)

    sign_in_as(owner)
    find("[data-test='member-org-switch-#{org_b.id}']", visible: :all).click

    expect(page).to have_current_path(root_path)
    expect(page).to have_css("[data-test='member-org-switcher']", text: "Org B")
  end
end
