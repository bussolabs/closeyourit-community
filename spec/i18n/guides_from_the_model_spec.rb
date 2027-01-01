# frozen_string_literal: true

require "rails_helper"

# CYRA-631 — the guides tell how the product really works: a number written by hand in their sentences goes on
# saying the old count when a step or a status is added, and nothing turns red.
RSpec.describe "the guides follow the model" do
  # Un numerale dentro una frase è un elenco scritto a mano che non si vede: sopravvive a ogni
  # cambiamento del modello dicendo il falso, e nessuna prova se ne accorge. Le poche voci in cui un
  # numero è legittimo stanno in un elenco CHIUSO: se cresce, questa prova diventa rossa e qualcuno
  # deve guardare perché.
  describe "nessun conteggio scritto a mano" do
    # Il numerale conta solo se è ATTACCATO a ciò che il modello enumera. In italiano «sei» è anche
    # un verbo — «sei tu a doverli guardare» — e un elenco di sole parole-numero segnalava quello,
    # cioè rumore che nessuno può togliere. Qui la regola dice quello che intende: quanti sono i
    # passaggi, gli stati, gli esiti, i modi.
    COSE_CONTATE = /passagg\w+|stat[io]|esit\w+|modi|pallin\w+|colonn\w+|steps?|status(?:es)?|outcomes?|ways?|dots?|columns?/i
    NUMERALI = /\b(due|tre|quattro|cinque|sei|sette|otto|two|three|four|five|six|seven|eight)\b[^.;:]{0,40}?#{COSE_CONTATE}/i

    # Le guide che raccontano il MODELLO. Un numero dentro una loro frase è un elenco scritto a mano:
    # sopravvive al cambiamento dicendo il falso. Altrove un numero è solo un numero — «due posti»,
    # «tre giorni» — e vietarlo ovunque farebbe una prova che nessuno può tenere verde.
    GUIDE_DEL_MODELLO = %w[approvals ticket_lifecycle].freeze

    # Esenzioni: numeri legittimi DENTRO quelle guide. Elenco chiuso — se cresce, questa prova
    # diventa rossa e qualcuno deve guardare perché.
    ESENTATE = [
      # Due SCHERMATE da cui si cambia lo stato, non due passaggi del modello.
      "member.guides.ticket_lifecycle.states_intro"
    ].freeze

    def self.foglie(albero, prefisso = "member.guides")
      albero.flat_map do |chiave, valore|
        percorso = "#{prefisso}.#{chiave}"
        valore.is_a?(Hash) ? foglie(valore, percorso) : [ [ percorso, valore.to_s ] ]
      end
    end

    %w[it en].each do |lingua|
      it "#{lingua}: nessuna voce annuncia quanti sono i passaggi, gli stati o gli esiti" do
        sotto_esame = GUIDE_DEL_MODELLO.flat_map do |guida|
          self.class.foglie(I18n.t("member.guides.#{guida}", locale: lingua), "member.guides.#{guida}")
        end
        colpevoli = sotto_esame
                        .reject { |chiave, _| ESENTATE.include?(chiave) }
                        .select { |_, testo| testo.match?(NUMERALI) }
                        .map(&:first)

        expect(colpevoli).to be_empty,
          "voci con un conteggio scritto a mano:\n#{colpevoli.join("\n")}"
      end
    end
  end
end
