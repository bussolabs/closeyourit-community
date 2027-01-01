# frozen_string_literal: true

require "rails_helper"

RSpec.describe Home::NextDecision do
  let(:organization) { create(:organization) }
  let(:account) { create(:account) }
  let!(:membership) { create(:membership, account:, organization:, role: :owner) }
  let(:project) { create(:project, organization:) }

  let(:visible_projects) { Projects::Project.where(id: project.id) }
  let(:visible_tickets) { Ticketing::Ticket.where(project_id: visible_projects.select(:id)) }

  def prossima(skipped: [])
    described_class.call(account:, organization:, visible_projects:, visible_tickets:, skipped:)
  end

  let(:review_status) { create(:ticket_status, :in_review, organization:) }

  # A ticket in review waiting for this account since that long: the plainest row of the queue.
  def create_review(waiting_for:)
    create(:ticket, organization:, project:, status: review_status, reviewer: account)
      .tap { |ticket| ticket.update_column(:updated_at, waiting_for.ago) }
  end

  describe "quando non c'è niente da decidere" do
    it "non torna nessuna card e dice che la coda è vuota" do
      risultato = prossima

      expect(risultato.card).to be_nil
      expect(risultato.card?).to be(false)
      expect(risultato.total).to be_zero
      expect(risultato.all_hidden?).to be(false)
    end
  end

  describe "quale decisione viene messa davanti" do
    it "sceglie la più vecchia" do
      vecchio = create_review(waiting_for: 3.days)
      create_review(waiting_for: 1.hour)

      expect(prossima.card.key).to eq("review:#{vecchio.id}")
    end

    it "conta tutte quelle in coda, non solo quella mostrata" do
      3.times { |n| create_review(waiting_for: (n + 1).days) }

      expect(prossima.total).to eq(3)
    end
  end

  describe "le decisioni rimandate a domani" do
    it "salta quella rimandata e mostra la successiva" do
      rimandato = create_review(waiting_for: 3.days)
      successivo = create_review(waiting_for: 2.days)
      create(:home_deferral, account:, organization:, card_key: "review:#{rimandato.id}")

      risultato = prossima

      expect(risultato.card.key).to eq("review:#{successivo.id}")
      expect(risultato.deferred_count).to eq(1)
    end

    it "continua a contarla fra quelle in coda: il totale dice quante ce ne sono, non quante ne vedo" do
      rimandato = create_review(waiting_for: 3.days)
      create(:home_deferral, account:, organization:, card_key: "review:#{rimandato.id}")

      expect(prossima.total).to eq(1)
    end

    it "torna a mostrarla quando il rimando è scaduto" do
      ticket = create_review(waiting_for: 3.days)
      create(:home_deferral, :expired, account:, organization:, card_key: "review:#{ticket.id}")

      expect(prossima.card.key).to eq("review:#{ticket.id}")
    end

    it "non risente del rimando di un'altra persona sulla stessa decisione" do
      ticket = create_review(waiting_for: 3.days)
      create(:home_deferral, account: create(:account), card_key: "review:#{ticket.id}")

      expect(prossima.card.key).to eq("review:#{ticket.id}")
    end

    it "dice che è tutto nascosto quando la coda non è vuota ma non resta niente da mostrare" do
      ticket = create_review(waiting_for: 3.days)
      create(:home_deferral, account:, organization:, card_key: "review:#{ticket.id}")

      risultato = prossima

      expect(risultato.card).to be_nil
      expect(risultato.all_hidden?).to be(true)
    end
  end

  describe "le decisioni messe da parte in questa sessione" do
    it "salta quelle saltate e le conta a parte" do
      saltato = create_review(waiting_for: 3.days)
      successivo = create_review(waiting_for: 2.days)

      risultato = prossima(skipped: [ "review:#{saltato.id}" ])

      expect(risultato.card.key).to eq("review:#{successivo.id}")
      expect(risultato.skipped_count).to eq(1)
    end
  end

  describe "quando la decisione sparisce sotto le mani" do
    it "passa alla successiva invece di rendere una card vuota" do
      sparito = create_review(waiting_for: 3.days)
      successivo = create_review(waiting_for: 2.days)

      # Fra il calcolo della coda e la risoluzione, una collega ha deciso la prima.
      allow(Home::Approvals::Detail).to receive(:call).and_wrap_original do |original, **kwargs|
        kwargs[:key] == "review:#{sparito.id}" ? nil : original.call(**kwargs)
      end

      expect(prossima.card.key).to eq("review:#{successivo.id}")
    end

    it "si arrende senza esplodere se non ne risolve nessuna" do
      2.times { |n| create_review(waiting_for: (n + 1).days) }
      allow(Home::Approvals::Detail).to receive(:call).and_return(nil)

      risultato = prossima

      expect(risultato.card).to be_nil
      expect(risultato.total).to eq(2)
    end
  end

  describe "isolamento fra organizzazioni" do
    it "non mostra una decisione di un progetto che non mi compete" do
      altro_progetto = create(:project, organization: create(:organization))
      # Mine by reviewer, so only the visible scope keeps it out.
      create(:ticket, organization: altro_progetto.organization, project: altro_progetto,
                      status: create(:ticket_status, :in_review, organization: altro_progetto.organization))
        .update_column(:reviewer_id, account.id)

      risultato = prossima

      expect(risultato.card).to be_nil
      expect(risultato.total).to be_zero
    end
  end
end
