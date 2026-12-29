# frozen_string_literal: true

require "rails_helper"

RSpec.describe Embeddings::Similarity do
  describe ".percent_between" do
    it "normalizes both vectors and clamps negative similarity" do
      expect(described_class.percent_between([ 3, 4 ], [ 0, 2 ])).to eq(80)
      expect(described_class.percent_between([ 1 ], [ -1 ])).to eq(0)
    end

    it "rounds on both sides of the duplicate threshold" do
      expect(described_class.percent_between(basis_vector(0), blend_vector(0, 1, weight: 0.896))).to eq(90)
      expect(described_class.percent_between(basis_vector(0), blend_vector(0, 1, weight: 0.894))).to eq(89)
    end

    it "returns nil for unusable vectors" do
      [ nil, [], [ 1 ], [ 0, 0 ], [ nil, 1 ], [ Float::NAN, 1 ] ].each do |vector|
        expect(described_class.percent_between(vector, [ 1, 0 ])).to be_nil
      end
    end
  end

  describe ".percent" do
    it "traduce la distanza coseno in somiglianza percentuale" do
      expect(described_class.percent(0.0)).to eq(100)
      expect(described_class.percent(0.10)).to eq(90)
      expect(described_class.percent(0.20)).to eq(80)
    end

    it "arrotonda all'intero: la somiglianza è una stima, non una misura di precisione" do
      expect(described_class.percent(0.154)).to eq(85)
      expect(described_class.percent(0.156)).to eq(84)
    end

    it "non scende sotto zero quando i testi sono opposti" do
      expect(described_class.percent(1.4)).to eq(0)
      expect(described_class.percent(2.0)).to eq(0)
    end

    it "torna nil senza distanza: un record non caricato per vicinanza non ha una somiglianza" do
      expect(described_class.percent(nil)).to be_nil
    end
  end

  describe ".score" do
    it "torna la somiglianza come frazione, senza arrotondare" do
      expect(described_class.score(0.104)).to be_within(1e-9).of(0.896)
    end

    it "è la percentuale a decidere, non la frazione: 0,896 vale 90 tondo" do
      # Il confronto fra i simili e la soglia si fa sul numero che si legge in pagina: filtrare
      # sulla frazione grezza scriverebbe «90%» accanto a un ticket che una soglia del 90% scarta.
      expect(described_class.percent(0.104)).to eq(90)
    end
  end

  describe "soglie del suggerimento duplicati" do
    it "ferma la creazione più in alto di quanto suggerisca: il pannello propone, il confronto blocca" do
      expect(Ticketing::Constants::DUPLICATE_GATE_SIMILARITY)
        .to be > Ticketing::Constants::DUPLICATE_PANEL_SIMILARITY
    end
  end
end
