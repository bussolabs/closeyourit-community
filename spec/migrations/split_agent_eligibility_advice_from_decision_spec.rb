# frozen_string_literal: true

require "rails_helper"
require Rails.root.join("db/migrate/20260903170000_split_agent_eligibility_advice_from_decision")

# CYRA-770 — a reset was stored as an opinion of the AI: this migration gives it back to the person who asked for it.
# The other half, the marks moved to the columns of the opinion, left with those columns. CYRA-1512
RSpec.describe SplitAgentEligibilityAdviceFromDecision do
  let(:organization) { create(:organization) }

  describe "azzeramenti registrati come valutazione automatica" do
    def riattribuisci!
      ActiveRecord::Migration.suppress_messages { described_class.new.riattribuisci_azzeramenti_storici }
    end

    let(:ticket) { create(:ticket, organization:) }
    let(:actor) { create(:account) }

    # Solo l'azzeramento porta un ticket a «da valutare»: il parere dell'AI dice sempre lavorabile o
    # non lavorabile. È questo a rendere i due casi distinguibili a posteriori senza indovinare.
    it "riattribuisce alla persona l'evento che riporta il ticket in attesa" do
      evento = Ticketing::Event.create!(ticket:, organization:, actor_id: actor.id,
                                        action: "agent_eligibility_evaluated",
                                        data: { "agent_eligibility" => { "from" => "allowed", "to" => "pending" } })

      riattribuisci!

      expect(evento.reload.action).to eq("agent_eligibility_overridden")
    end

    it "lascia dov'è il parere dell'AI, che non porta mai in attesa" do
      evento = Ticketing::Event.create!(ticket:, organization:, actor_id: actor.id,
                                        action: "agent_eligibility_evaluated",
                                        data: { "agent_eligibility" => { "from" => "pending", "to" => "allowed" } })

      riattribuisci!

      expect(evento.reload.action).to eq("agent_eligibility_evaluated")
    end

    it "non tocca un evento senza attore: non avrebbe nessuno da mostrare al posto del robot" do
      evento = Ticketing::Event.create!(ticket:, organization:, actor_id: nil,
                                        action: "agent_eligibility_evaluated",
                                        data: { "agent_eligibility" => { "from" => "allowed", "to" => "pending" } })

      riattribuisci!

      expect(evento.reload.action).to eq("agent_eligibility_evaluated")
    end
  end
end
