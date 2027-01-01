# frozen_string_literal: true

require "rails_helper"

# Chi entra nel backfill delle etichette e chi no (CYRA-266). È la decisione che, sbagliata, salta
# ticket in silenzio o ne riscrive di già a posto — e vive dentro un rake, cioè nel posto che nessuno
# guarda finché non ha già fatto danni.
RSpec.describe Ticketing::RelabelCandidates do
  let(:organization) { create(:organization) }
  let(:project) { create(:project, organization:) }

  def ticket_with(analysis, **attributes)
    create(:ticket, organization:, project:, technical_analysis: analysis, **attributes)
  end

  def candidates(**options) = described_class.call(**options)

  it "prende le analisi senza etichette" do
    ticket = ticket_with("Un muro di prosa senza nessun appiglio.")

    expect(candidates).to include(ticket)
  end

  it "salta le analisi che le etichette ce l'hanno già" do
    ticket_with("**Approccio:** già a posto.")

    expect(candidates).to be_empty
  end

  # Basta UNA etichetta del vocabolario: un'analisi che apre con **Fatto:** è già nella forma, anche
  # se non le ha tutte.
  it "riconosce anche una sola etichetta" do
    ticket_with("Testo introduttivo.\n\n**Rischi:** qualcosa può rompersi.")

    expect(candidates).to be_empty
  end

  it "salta i ticket senza analisi" do
    ticket_with(nil)
    ticket_with("")

    expect(candidates).to be_empty
  end

  it "salta i ticket già riscritti" do
    ticket_with("Prosa da riscrivere.", analysis_relabeled_at: 1.hour.ago)

    expect(candidates).to be_empty
  end

  # CYRA-1512 — the machines are off for good: a run they left open locks no text any more.
  it "takes a ticket with an old run still open" do
    ticket = ticket_with("Prosa da riscrivere.")
    leave_old_run(ticket, triage_started_at: 1.minute.ago)

    expect(candidates).to eq([ ticket ])
  end

  describe "il limite" do
    before { 3.times { |i| ticket_with("Prosa numero #{i} da riscrivere.") } }

    it "conta i ticket presi, non quelli scartati" do
      expect(candidates(limit: 2).length).to eq(2)
    end

    it "senza limite li prende tutti" do
      expect(candidates.length).to eq(3)
    end
  end

  # CYRA-765 — the AI comes with the system: the tickets of every organization count.
  describe "organizzazioni diverse" do
    it "prende anche i ticket di un'altra organizzazione" do
      altra = create(:organization)
      progetto = create(:project, organization: altra)
      altrui = create(:ticket, organization: altra, project: progetto,
                               technical_analysis: "Prosa di un'altra organizzazione.")

      expect(candidates).to include(altrui)
    end
  end
end
