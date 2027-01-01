# frozen_string_literal: true

require "rails_helper"

# CYRA-392 — l'interfaccia italiana mostrava stati, priorità e fasi in inglese, con durate come
# "10 days"/"about 3 hours". Qui si blinda che il lessico dei ticket sia scritto in italiano (e in
# inglese, per gli account in lingua inglese) e che le durate relative siano localizzate.
RSpec.describe "Lessico ticket in italiano (CYRA-392)", type: :model do
  include ActionView::Helpers::DateHelper

  STATUS_CODES = %w[open in_progress in_review resolved closed].freeze
  PRIORITY_CODES = %w[low medium high].freeze
  # La striscia delle schede del ticket: unica sorgente dei nomi resi in pagina.
  STRISCIA = Rails.root.join("app/views/member/tickets/_ticket_tabs.html.erb")

  # Il sotto-albero effettivo, letto dal file YAML (nessun fallback silenzioso: la parità it/en la
  # garantisce il confronto diretto, non I18n.t che ricadrebbe su it per una chiave en mancante).
  def yaml_node(file, dotted)
    data = YAML.load_file(Rails.root.join(file))
    locale = data.keys.first
    dotted.split(".").reduce(data.fetch(locale)) { |acc, key| acc.is_a?(Hash) ? acc[key] : nil }
  end

  def yaml_keys(file, dotted)
    node = yaml_node(file, dotted)
    node.is_a?(Hash) ? node.keys.map(&:to_s).sort : []
  end

  def texts_in(node) = node.is_a?(Hash) ? node.values.flat_map { |value| texts_in(value) } : Array(node)

  # CYRA-820 — l'elenco delle schede si LEGGE dalla striscia invece di essere ricopiato qui. Copiato,
  # una scheda nuova poteva comparire in pagina senza il suo nome: l'elenco in questo file restava
  # fermo e la prova passava lo stesso — è esattamente com'è arrivata «Questions» in produzione.
  def schede_della_striscia
    riga = File.readlines(STRISCIA).find { |r| r.include?("|name, icon|") }
    return [] if riga.nil?

    riga.scan(/\[\s*"([a-z_]+)"\s*,/).flatten
  end

  describe "status e priorità localizzati per code (senza toccare il code)" do
    it "espone tutti gli status di default in it e in en" do
      %w[it en].each do |locale|
        STATUS_CODES.each do |code|
          expect(I18n.t("ticketing.statuses.#{code}", locale: locale, raise: true)).to be_present
        end
      end
    end

    it "espone tutte le priorità di default in it e in en" do
      %w[it en].each do |locale|
        PRIORITY_CODES.each do |code|
          expect(I18n.t("ticketing.priorities.#{code}", locale: locale, raise: true)).to be_present
        end
      end
    end

    it "usa davvero l'italiano (non copie inglesi)" do
      expect(I18n.t("ticketing.statuses.in_review", locale: :it)).to eq("In revisione")
      expect(I18n.t("ticketing.statuses.resolved", locale: :it)).to eq("Risolto")
      expect(I18n.t("ticketing.priorities.high", locale: :it)).to eq("Alta")
    end

    it "tiene it ed en allineati sulle stesse chiavi" do
      %w[statuses priorities status_hints].each do |group|
        it_keys = yaml_keys("config/locales/ticketing/it.yml", "ticketing.#{group}")
        en_keys = yaml_keys("config/locales/ticketing/en.yml", "ticketing.#{group}")
        expect(it_keys).to eq(en_keys)
      end
    end
  end

  describe "una frase per stato: chi decide e il passo successivo" do
    it "ogni status di default ha la sua riga in it e in en" do
      %w[it en].each do |locale|
        STATUS_CODES.each do |code|
          expect(I18n.t("ticketing.status_hints.#{code}", locale: locale, raise: true)).to be_present
        end
      end
    end
  end

  # CYRA-820 — in mezzo a cinque nomi italiani la striscia diceva «Questions»: la voce non esisteva
  # in NESSUNA delle due lingue, quindi la parità restava verde (locale_parity_spec confronta it con
  # en) e i18n stampava a chi legge l'humanize della chiave. I nomi delle schede si compongono a
  # runtime (`t("member.tickets.tabs.#{name}")`), e raw_keys_on_screen_spec lascia fuori di proposito
  # le chiavi composte: la guardia è questa.
  describe "i nomi delle schede del ticket" do
    it "la striscia si lascia leggere: è da lì che arriva l'elenco, non da una copia scritta qui" do
      expect(schede_della_striscia).to include("detail", "questions", "discussion")
    end

    it "ogni scheda ha il suo nome scritto in it e in en" do
      %w[it en].each do |locale|
        nomi = yaml_node("config/locales/member/#{locale}.yml", "member.tickets.tabs") || {}
        mancanti = schede_della_striscia - nomi.keys.map(&:to_s)

        expect(mancanti).to be_empty, "schede senza nome in #{locale}: #{mancanti.join(', ')}"
      end
    end

    it "tiene it ed en allineate sulle stesse schede" do
      expect(yaml_keys("config/locales/member/it.yml", "member.tickets.tabs"))
        .to eq(yaml_keys("config/locales/member/en.yml", "member.tickets.tabs"))
    end

    # La scheda si chiama come la pagina che apre: due nomi per lo stesso posto sono due posti.
    it "chiama la scheda col nome del titolo che apre" do
      %w[it en].each do |locale|
        expect(I18n.t("member.tickets.tabs.questions", locale:, raise: true))
          .to eq(I18n.t("member.tickets.questions.title", locale:, raise: true))
      end

      expect(I18n.t("member.tickets.tabs.questions", locale: :it)).to eq("Domande")
      expect(I18n.t("member.tickets.tabs.questions", locale: :en)).to eq("Questions")
    end
  end

  # The Automation tab left with the machines: no text of the ticket pages, old history rows included, sends
  # the reader there. CYRA-1512
  it "names no tab that is gone" do
    texts = %w[it en].flat_map { |locale| texts_in(yaml_node("config/locales/member/#{locale}.yml", "member.tickets")) }

    expect(texts.grep(/scheda «?Automazione|Automation tab/)).to be_empty
  end

  describe "durate relative localizzate" do
    it "in italiano non escono in inglese" do
      freeze_time do
        I18n.with_locale(:it) do
          expect(time_ago_in_words(3.days.ago)).to eq("3 giorni")
          expect(time_ago_in_words(2.hours.ago)).to include("ore")
        end
      end
    end
  end

  # The technical analysis labels stay in Italian in every language: the English hint says why. CYRA-1110
  it "tells English readers why the analysis labels are Italian" do
    placeholder = I18n.t("member.tickets.form.technical_analysis_placeholder", locale: :en)
    expect(placeholder.lines.first).to include("Italian")
    expect(placeholder).to include("Approccio:", "Perché:", "Rischi:", "Aperto:")
  end
end
