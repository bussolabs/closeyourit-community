# frozen_string_literal: true

require "rails_helper"

# CYRA-702 — the card in the queue is short: the whole text of a delivery is on the full page.
RSpec.describe "Member::Home::Approvals card compatta", type: :request do
  let(:org) { create(:organization) }
  let(:owner) { create(:account) }
  let(:project) { create(:project, organization: org) }

  before do
    create(:membership, account: owner, organization: org, role: :owner)
  end

  def sign_in(account)
    post login_path, params: { email: account.email, password: "Secret123!" }
  end

  describe "card di review nella coda" do
    def review_ticket(**attributes)
      create(:ticket, organization: org, project:,
                      status: create(:ticket_status, :in_review, organization: org), reviewer: owner, **attributes)
    end

    it "mostra il primo paragrafo del verbale e rimanda alla pagina intera per il resto" do
      ticket = review_ticket(title: "Da revisionare", description: "Descrizione lunga del ticket.",
                             technical_analysis: "Analisi tecnica con nomi di classi.")
      create(:ticket_report, ticket:, organization: org,
                             body: "Ho corretto il salvataggio e aggiunto le prove.\n\nDettaglio tecnico: concern e macro.")
      sign_in(owner)

      get member_home_approvals_path(item: "review:#{ticket.id}")

      expect(response.body).to include("Ho corretto il salvataggio e aggiunto le prove.")
      expect(response.body).not_to include("Dettaglio tecnico: concern e macro.")
      expect(response.body).not_to include("Descrizione lunga del ticket.")
      expect(response.body).not_to include("Analisi tecnica con nomi di classi.")
      expect(response.body).to include('data-test="approvals-compact-more"')
    end

    it "senza verbale mostra il primo paragrafo della descrizione, tagliato" do
      ticket = review_ticket(title: "Da revisionare",
                             description: "Il pulsante salva non risponde.\n\nPassi per riprodurre lunghi.")
      sign_in(owner)

      get member_home_approvals_path(item: "review:#{ticket.id}")

      expect(response.body).to include('data-test="approvals-detail-report-none"')
      expect(response.body).to include('data-test="approvals-compact-ticket-gist"')
      expect(response.body).to include("Il pulsante salva non risponde.")
      expect(response.body).not_to include("Passi per riprodurre lunghi.")
    end

    it "sulla pagina intera restano verbale integrale, descrizione e analisi" do
      ticket = review_ticket(title: "Da revisionare", description: "Descrizione lunga del ticket.",
                             technical_analysis: "Analisi tecnica con nomi di classi.")
      create(:ticket_report, ticket:, organization: org,
                             body: "Ho corretto il salvataggio e aggiunto le prove.\n\nDettaglio tecnico: concern e macro.")
      sign_in(owner)

      get member_home_approvals_item_path(kind: "review", id: ticket.id)

      expect(response.body).to include("Dettaglio tecnico: concern e macro.")
      expect(response.body).to include("Descrizione lunga del ticket.")
      expect(response.body).to include("Analisi tecnica con nomi di classi.")
    end

    it "senza verbale continua a dichiararlo anche in card compatta" do
      ticket = review_ticket(title: "Da revisionare")
      sign_in(owner)

      get member_home_approvals_path(item: "review:#{ticket.id}")

      expect(response.body).to include(I18n.t("member.approvals.delivered.none"))
    end
  end
end
