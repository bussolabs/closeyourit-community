# frozen_string_literal: true

require "rails_helper"

# The job that rewrites the analysis of ONE ticket with labels (CYRA-266). Here are the promises the service
# alone cannot make: the original stays readable, and a failure leaves things as they were.
RSpec.describe Ticketing::RelabelAnalysisJob do
  let(:organization) { create(:organization) }
  let(:project) { create(:project, organization:) }
  let(:plain) { "Il contatore avvisava troppo tardi. Ho aggiunto una costante col bersaglio." }
  let(:ticket) { create(:ticket, organization:, project:, technical_analysis: plain) }
  let(:relabelled) { "**Approccio:** costante col bersaglio.\n\n**Rischi:** nessuno." }

  # CYRA-547 — la riscrittura gira sulla chiave dell'organizzazione del ticket.

  def stub_relabel(value: relabelled, error: nil)
    result = error ? Result.err(error) : Result.ok(value)
    allow(Ticketing::RelabelAnalysis).to receive(:call).and_return(result)
  end

  def run = described_class.new.perform(ticket_id: ticket.id)

  describe "la riscrittura" do
    before { stub_relabel }

    it "scrive il testo nuovo e marca il ticket" do
      run

      expect(ticket.reload.technical_analysis).to eq(relabelled)
      expect(ticket.analysis_relabeled_at).to be_present
    end

    # È la ragione per cui non serve nessuna colonna di backup: il testo di prima resta nella
    # cronologia, nella stessa forma che usa una modifica fatta a mano.
    it "lascia l'originale nella cronologia" do
      expect { run }.to change { ticket.events.where(action: "updated").count }.by(1)

      expect(ticket.events.where(action: "updated").last.data["technical_analysis"]).to eq([ plain, relabelled ])
    end

    it "non attribuisce la modifica a una persona" do
      run

      expect(ticket.events.where(action: "updated").last.actor).to be_nil
    end

    it "riaccoda l'embedding, che fuori da UpdateTicket non arriva da solo" do
      expect { run }.to have_enqueued_job(Ticketing::EmbedTicketJob)
    end

    it "leaves the mark a person put on the ticket" do
      ticket.update!(agent_eligibility: :blocked, agent_eligibility_source: :human)

      run

      expect(ticket.reload).to be_people_only
    end

    # CYRA-1512 — the machines are off for good: a run they left open locks no text any more.
    it "rewrites a ticket with an old run still open" do
      leave_old_run(ticket, triage_started_at: 1.minute.ago)

      run

      expect(ticket.reload.technical_analysis).to eq(relabelled)
    end
  end

  describe "quando non c'è niente da fare" do
    it "marca il ticket senza scrivere se il service dice che è già a posto" do
      stub_relabel(value: nil)

      expect { run }.not_to change { ticket.reload.technical_analysis }
      expect(ticket.reload.analysis_relabeled_at).to be_present
    end

    it "non rifà un ticket già riscritto" do
      ticket.update_column(:analysis_relabeled_at, 1.hour.ago)
      expect(Ticketing::RelabelAnalysis).not_to receive(:call)

      run
    end

    it "non esplode su un ticket cancellato fra accodamento ed esecuzione" do
      id = ticket.id
      ticket.destroy!

      expect { described_class.new.perform(ticket_id: id) }.not_to raise_error
    end
  end

  describe "i confini da non superare" do
    it "si ferma se il god ha tirato il freno" do
      allow(Ai::Feature).to receive(:disabled?).with(:analysis_relabel).and_return(true)
      expect(Ticketing::RelabelAnalysis).not_to receive(:call)

      run

      expect(ticket.reload.analysis_relabeled_at).to be_nil
    end

    # Nessun ripiego, a nessun tentativo: l'analisi di prima è già leggibile, una riscritta male no.
    it "rilancia l'errore e lascia il campo intatto" do
      stub_relabel(error: AppError.new("boom", code: "R502-RELABEL-001"))

      expect { run }.to raise_error(AppError)
      expect(ticket.reload.technical_analysis).to eq(plain)
      expect(ticket.analysis_relabeled_at).to be_nil
    end
  end
end
