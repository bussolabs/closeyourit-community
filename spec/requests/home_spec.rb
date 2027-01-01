# frozen_string_literal: true

require "rails_helper"

RSpec.describe "Home", type: :request do
  let(:org) { create(:organization) }
  let(:owner) { create(:account) }
  let(:member) { create(:account) }
  let(:project) { create(:project, organization: org) }
  let(:in_review) { create(:ticket_status, :in_review, organization: org) }

  before do
    create(:membership, account: owner, organization: org, role: :owner)
    create(:membership, account: member, organization: org, role: :member)
  end

  def sign_in(account)
    post login_path, params: { email: account.email, password: "Secret123!" }
  end

  def html = Nokogiri::HTML(response.body)

  # A review the owner was asked for, waiting since the given time.
  def review(since: 2.days.ago, reviewer: owner)
    create(:ticket, organization: org, project:, status: in_review, reviewer:)
      .tap { |ticket| ticket.update_column(:updated_at, since) }
  end

  # CYRA-321 aveva messo in fondo alla home un blocco «e adesso?» con tre uscite, perché finita la
  # coda la pagina non portava da nessuna parte. Tolto: la navigazione le porta già tutte, e in
  # fondo a una pagina che mostra UNA cosa da decidere quel blocco era l'unica cosa lunga.
  describe "in fondo alla home non c'è più niente da leggere" do
    it "non rende il vecchio blocco «e adesso?»" do
      sign_in(owner)

      get root_path

      expect(html.at_css("[data-test='home-next-steps']")).to be_nil
    end

    # Absence alone is not enough, a broken page would pass it: with a decision in front, the page ends with it.
    it "ends with the decision when there is one" do
      review
      sign_in(owner)

      get root_path

      expect(html.at_css("[data-test='decision-columns']")).to be_present
      expect(html.at_css("[data-test='home-next-steps']")).to be_nil
    end
  end

  # CYRA-657 — la home mostra UNA decisione, non quattro elenchi.
  describe "la decisione in home" do
    # CYRA-884 — the project sits on one line above the decision instead of a left column.
    it "shows the oldest decision with the project on one line and the actions on the right" do
      oldest = review(since: 5.days.ago)
      review(since: 1.hour.ago)
      sign_in(owner)

      get root_path

      page = html
      expect(page.at_css("[data-test='decision-code']").text).to eq(oldest.code)
      expect(page.at_css("[data-test='decision-columns']")).to be_present
      expect(page.at_css("[data-test='decision-strip'] [data-test='decision-project']").text).to eq(project.name)
      expect(page.at_css("[data-test='decision-strip'] [data-test='decision-waited']")).to be_present
      expect(page.at_css("[data-test='project-aside']")).to be_nil
      expect(page.at_css("[data-test='approvals-decision']")).to be_present
      expect(page.at_css("[data-test='decision-not-now']")).to be_present
    end

    it "says how many are left, and the number is the whole queue" do
      # Bulk setup: the tenant checks run once per ticket. The page is rendered later, under the scan.
      allow_n_plus_one { 3.times { |n| review(since: (n + 1).days.ago) } }
      sign_in(owner)

      get root_path

      expect(html.at_css("[data-test='home-count-total']").text).to include("3")
      expect(html.at_css("[data-test='home-see-all']")).to be_present
    end

    # B25 — the Home has the page header like every member page; it replaced the thin queue bar
    # (CYRA-657), whose numbers became its counts and whose links became its actions.
    it "opens with the page header, carrying the queue numbers and the back and see-all actions" do
      first = review(since: 5.days.ago)
      review(since: 2.days.ago)
      sign_in(owner)
      post member_home_card_skip_path, params: { item: "review:#{first.id}" }

      get root_path

      header = html.at_css("[data-test='home-header']")
      expect(header.at_css("h1").text.strip).to eq("Home")
      expect(header.at_css("[data-test='home-header-subtitle']")).to be_present
      expect(header.at_css("[data-test='home-queue-bar'] [data-test='home-count-total']")).to be_present
      expect(header.at_css("[data-test='home-header-actions'] [data-test='home-back']")).to be_present
      expect(header.at_css("[data-test='home-header-actions'] [data-test='home-see-all']")).to be_present
      expect(header.at_css("[data-test='home-header-collapse']")).to be_present
      expect(html.css("h1").size).to eq(1)
    end

    it "comes back here after deciding from here, not to the board" do
      review
      sign_in(owner)

      get root_path

      action = html.at_css("[data-test='approvals-approve']").ancestors("form").first
      expect(action["action"]).to include("return_to=home")
    end
  end

  describe "quando non c'è niente da decidere" do
    it "says so, and has nothing to decide" do
      sign_in(owner)

      get root_path

      expect(html.at_css("[data-test='home-empty-done']")).to be_present
      expect(html.at_css("[data-test='decision-subject']")).to be_nil
    end
  end

  describe "scoping per-membro (nessun leak cross-progetto)" do
    it "hides from a member the decision of a project he is not in" do
      review(reviewer: member)
      sign_in(member)

      get root_path

      expect(html.at_css("[data-test='decision-subject']")).to be_nil
      expect(html.at_css("[data-test='home-empty-done']")).to be_present
    end
  end

  describe "senza organizzazione" do
    it "lo dice invece di mandare da qualche altra parte" do
      solitario = create(:account)
      sign_in(solitario)

      get root_path

      expect(response).to have_http_status(:ok)
      expect(html.at_css("[data-test='home-no-org']")).to be_present
      # The header toggle saves to an endpoint that needs an organization: no header, no lost choice.
      expect(html.at_css("[data-test='home-header']")).to be_nil
    end
  end

  # CYRA-861 — in home a vista restano approva, altre scelte, salta e rimanda.
  describe "i gesti a vista sulla scheda" do
    it "on the home, reject and ask wait inside the closed «Other choices»" do
      review
      sign_in(owner)

      get root_path

      more = html.at_css("details[data-test='approvals-more-choices']")
      expect(more).to be_present
      expect(more["open"]).to be_nil
      expect(more.at_css("[data-test='approvals-reject']")).to be_present
      expect(more.at_css("[data-test='approvals-ask']")).to be_present
      expect(html.at_css("[data-test='approvals-approve']")).to be_present
      expect(html.at_css("details[data-test='approvals-note'] [data-test='approvals-approve-note']")).to be_present
      expect(html.at_css("[data-test='decision-not-now'] p")).to be_nil
      expect(html.at_css("[data-test='decision-skip']")["title"]).to eq(I18n.t("member.home.decision.skip_hint"))
    end

    it "keeps the panel open on the full page" do
      ticket = review
      sign_in(owner)

      get member_home_approvals_item_path(kind: "review", id: ticket.id)

      expect(html.at_css("[data-test='approvals-more-choices']")).to be_nil
      expect(html.at_css("[data-test='approvals-reject']")).to be_present
      expect(html.at_css("details[data-test='approvals-note'][open]")).to be_present
    end
  end

  # CYRA-884 — the bar says what kind of decisions are waiting and how long the oldest has waited.
  describe "queue sentence" do
    it "breaks the total down by state with the filter labels and names the oldest wait" do
      allow_n_plus_one do
        review(since: 3.days.ago)
        review(since: 1.hour.ago)
        create(:secret_change_request, organization: org, project:, requested_by: create(:account))
      end
      sign_in(owner)

      get root_path

      breakdown = html.at_css("[data-test='home-count-breakdown']").text.squish
      expect(breakdown).to include("#{I18n.t('member.approvals.filters.review')} 2")
      expect(breakdown).to include("#{I18n.t('member.approvals.filters.secret_change')} 1")
      expect(html.at_css("[data-test='home-count-total']").text).to include("3")
      expect(html.at_css("[data-test='home-count-oldest']")).to be_present
    end

    it "shows no breakdown when nothing is queued" do
      sign_in(owner)

      get root_path

      expect(html.at_css("[data-test='home-count-breakdown']")).to be_nil
    end
  end

  # CYRA-884 — one line under the approve button says what happens next, on the home only.
  describe "after approving" do
    it "tells what happens after approving, only on the home" do
      ticket = review
      sign_in(owner)

      get root_path
      expect(html.at_css("[data-test='approvals-approve-hint']").text)
        .to include(I18n.t("member.approvals.approve_hint.review"))

      get member_home_approvals_item_path(kind: "review", id: ticket.id)
      expect(html.at_css("[data-test='approvals-approve-hint']")).to be_nil
    end
  end
end
