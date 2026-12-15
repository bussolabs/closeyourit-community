# frozen_string_literal: true

require "rails_helper"

# CYRA-735 — la rimozione dei dati personali dal dato in ingresso vive qui, in un punto solo, e i tre
# canali che portano testo scritto dalle persone (errori, log, campioni dei server) la applicano tutti.
# Prima esisteva compiuta solo nel canale errori: il canale log redigeva le sole chiavi sensibili dei
# dati strutturati e lasciava intatto il testo del messaggio, e il canale server — che trasporta i log
# di sistema della macchina, la sorgente più libera di tutte — non redigeva niente.
#
# Denylist canonica condivisa con gli SDK: closeyourit-docs/decisions/2026-07-09-pii-scrub-parity.md.
RSpec.describe Ingest::PiiScrubbing, type: :service do
  # Un mixin si prova sul suo contratto, non attraverso le classi che lo includono.
  let(:scrubber) { Class.new { include Ingest::PiiScrubbing }.new }

  it "discards oversized text entirely, including credentials across and beyond the scan boundary" do
    limit = described_class::SECRET_SCAN_MAX_BYTES
    [ "x" * (limit + 1), "x" * (limit - 10) + " ghp_" + "0" * 36,
      "é" * limit + " private suffix", "-----BEGIN PRIVATE KEY-----\n" * limit ].each do |text|
      expect(scrubber.scrub_message(text)).to eq("[FILTERED:scan_limit]")
      expect(scrubber.scrub_secrets(text)).to eq("[FILTERED:scan_limit]")
    end
    expect(scrubber.scrub_message("x" * limit)).to eq("x" * limit)
    expect(scrubber.scrub_message("[FILTERED:scan_limit]")).to eq("[FILTERED:scan_limit]")
  end

  it "checks the shared fixture bytes against the distribution manifest" do
    manifest = JSON.parse(Rails.root.join("spec/fixtures/ingest/secret_scrubbing_manifest.json").read)
    fixture = Rails.root.join(manifest.fetch("path"))
    expect(Digest::SHA256.file(fixture).hexdigest).to eq(manifest.fetch("sha256"))
    expect(JSON.parse(fixture.read).fetch("cases").size).to eq(manifest.fetch("case_count"))
  end

  it "protects every exact header name after collision numbering" do
    Ingest::PiiScrubbing::SENSITIVE_HEADER_NAMES.each do |name|
      [ "_2", "_3", "_10", "_2_3" ].each do |suffix|
        key = "#{name.upcase}#{suffix}"
        expect(scrubber.scrub_headers(key => "private")).to eq(key => "[FILTERED]")
      end
    end
  end

  it "strips queries from numbered URL fields without matching unrelated names" do
    %w[url uri href location referer referrer].each do |name|
      key = "#{name.upcase}_2_3"
      expect(scrubber.scrub_value(key => "/path?secret=value")).to eq(key => "/path")
    end
    expect(scrubber.scrub_value("url_count" => "kept", "location_1" => "kept")).to eq("url_count" => "kept", "location_1" => "kept")
  end

  describe "#scrub_value" do
    it "redige il valore di una chiave sensibile e lascia il resto intatto" do
      expect(scrubber.scrub_value("password" => "hunter2", "area" => "checkout"))
        .to eq("password" => "[FILTERED]", "area" => "checkout")
    end

    it "scende dentro hash annidati e liste di hash" do
      sporco = { "users" => [ { "token" => "t", "id" => 1 } ], "meta" => { "api_key" => "k" } }

      expect(scrubber.scrub_value(sporco))
        .to eq("users" => [ { "token" => "[FILTERED]", "id" => 1 } ], "meta" => { "api_key" => "[FILTERED]" })
    end

    it "strippa la query dai valori che sono un indirizzo di pagina (può portare token ed email)" do
      expect(scrubber.scrub_value("url" => "https://x.test/pay?token=SECRET"))
        .to eq("url" => "https://x.test/pay")
    end

    it "conserva le chiavi: si redige il valore, non il nome del campo" do
      expect(scrubber.scrub_value("email" => "a@b.test").keys).to eq(%w[email])
    end

    it "lascia com'è ciò che non è una struttura (numeri, booleani, nil, testo libero)" do
      expect(scrubber.scrub_value(42)).to eq(42)
      expect(scrubber.scrub_value(nil)).to be_nil
      expect(scrubber.scrub_value("testo qualunque")).to eq("testo qualunque")
    end

    it "non modifica l'oggetto ricevuto: torna una copia redatta" do
      originale = { "password" => "hunter2" }
      scrubber.scrub_value(originale)

      expect(originale["password"]).to eq("hunter2")
    end
  end

  describe "#scrub_message (testo libero)" do
    it "redige i valori sensibili scritti come chiave=valore dentro una frase" do
      expect(scrubber.scrub_message("GET /pay?token=SECRET&plan=pro"))
        .to eq("GET /pay?token=[FILTERED]&plan=pro")
    end

    it "lascia intatto tutto il resto del testo: non è una censura, è una redazione mirata" do
      expect(scrubber.scrub_message("connessione rifiutata su porta 5432"))
        .to eq("connessione rifiutata su porta 5432")
    end

    it "non svuota mai un messaggio: al posto del valore resta il segnaposto" do
      expect(scrubber.scrub_message("password=hunter2")).to eq("password=[FILTERED]")
    end

    # Il valore di un indirizzo non è sensibile, ma la sua query sì: se il primo pezzo si mangia
    # anche il resto, il token dentro la query esce in chiaro.
    it "redige il parametro sensibile dentro un indirizzo assegnato a una chiave innocua" do
      expect(scrubber.scrub_message("url=https://x.test/a?token=SECRET"))
        .to eq("url=https://x.test/a?token=[FILTERED]")
    end

    it "un valore che contiene il segno di uguale viene redatto per intero" do
      expect(scrubber.scrub_message("token=YWJjZA==")).to eq("token=[FILTERED]")
    end
  end

  # Le altre tre forme in cui un dato personale finisce dentro un testo libero: l'intestazione
  # scritta col due punti, il dato strutturato citato fra virgolette, l'indirizzo email nudo.
  describe "#scrub_message: le forme diverse da chiave=valore" do
    it "redige il valore di un'intestazione di autenticazione fino a fine riga" do
      expect(scrubber.scrub_message("Authorization: Bearer SECRET"))
        .to eq("Authorization: [FILTERED]")
    end

    it "redige un cookie intero, non il primo pezzo (le coppie sono separate da punto e virgola)" do
      expect(scrubber.scrub_message("Cookie: a=1; sid=SECRET")).to eq("Cookie: [FILTERED]")
    end

    it "l'intestazione redatta non si porta via le righe successive" do
      expect(scrubber.scrub_message("Authorization: Bearer SECRET\nGET /ok"))
        .to eq("Authorization: [FILTERED]\nGET /ok")
    end

    it "redige il valore citato di una chiave sensibile in un dato strutturato" do
      expect(scrubber.scrub_message('{"password":"hunter2","user":"mario"}'))
        .to eq('{"password":"[FILTERED]","user":"mario"}')
    end

    # CYRA-1123 — sotto una chiave sensibile il valore può essere un blocco o un elenco: la regex del
    # valore fra virgolette non lo riconosceva e il segreto annidato usciva in chiaro.
    it "redige un blocco annidato sotto una chiave sensibile con un solo segnaposto" do
      expect(scrubber.scrub_message('{"token": {"value": "SECRET", "meta": {"exp": 1}}, "user": "mario"}'))
        .to eq('{"token": "[FILTERED]", "user": "mario"}')
    end

    it "redige un elenco sotto una chiave sensibile per intero" do
      expect(scrubber.scrub_message('{"tokens":["T1","T2","T3"],"area":"pay"}'))
        .to eq('{"tokens":"[FILTERED]","area":"pay"}')
    end

    it "una parentesi dentro un testo del blocco non chiude il blocco" do
      expect(scrubber.scrub_message('{"session":{"note":"} ]","id":"SECRET"},"ok":1}'))
        .to eq('{"session":"[FILTERED]","ok":1}')
    end

    it "redige il valore semplice citato dentro un altro testo (virgolette precedute da una barra)" do
      expect(scrubber.scrub_message('body="{\"password\":\"hunter2\",\"user\":\"mario\"}"'))
        .to eq('body="{\"password\":\"[FILTERED]\",\"user\":\"mario\"}"')
    end

    it "redige il blocco citato dentro un altro testo, anche con virgolette annidate nel valore" do
      testo = '{"payload":"{\"token\":{\"v\":\"SE\\\\\"CRET\"},\"user\":\"mario\"}"}'

      expect(scrubber.scrub_message(testo))
        .to eq('{"payload":"{\"token\":\"[FILTERED]\",\"user\":\"mario\"}"}')
    end

    # Un nome di chiave con escape Unicode è la stessa chiave per chi decodifica il dato: `to`, la
    # `k` scritta come escape, `en` è `token`, e il suo blocco non deve uscire in chiaro. Gli escape
    # si costruiscono qui, così nel sorgente non c'è niente che un editor possa decodificare.
    def escape_unicode(text, backslashes: 1, upcase: false)
      text.each_char.map do |char|
        hex = format("%04x", char.ord)
        "#{"\\" * backslashes}u#{upcase ? hex.upcase : hex}"
      end.join
    end

    it "redige il blocco sotto una chiave sensibile scritta con escape Unicode" do
      chiave = "to#{escape_unicode("k")}en"

      expect(scrubber.scrub_message(%({"#{chiave}":{"value":"SECRET"},"user":"mario"})))
        .to eq(%({"#{chiave}":"[FILTERED]","user":"mario"}))
    end

    it "decodifica gli escape Unicode della chiave anche nel dato citato dentro un altro testo" do
      chiave = "pass#{escape_unicode("w", backslashes: 2)}ord"
      testo = %(body="{\\"#{chiave}\\":{\\"v\\":\\"hunter2\\"},\\"user\\":\\"mario\\"}")

      expect(scrubber.scrub_message(testo))
        .to eq(%(body="{\\"#{chiave}\\":\\"[FILTERED]\\",\\"user\\":\\"mario\\"}"))
    end

    it "decodifica la chiave scritta tutta in escape, anche maiuscoli" do
      chiave = escape_unicode("TOKEN", upcase: true)

      expect(scrubber.scrub_message(%({"#{chiave}":"SECRET"}))).to eq(%({"#{chiave}":"[FILTERED]"}))
    end

    it "una chiave innocua scritta con escape resta innocua" do
      chiave = escape_unicode("user")

      expect(scrubber.scrub_message(%({"#{chiave}":"mario"}))).to eq(%({"#{chiave}":"mario"}))
    end

    it "un escape malformato nel nome della chiave non ferma il filtro" do
      chiave = escape_unicode("x").sub("0078", "d800") # metà di una coppia, senza l'altra metà

      expect(scrubber.scrub_message(%({"#{chiave}x":"chiaro","token":"SECRET"})))
        .to eq(%({"#{chiave}x":"chiaro","token":"[FILTERED]"}))
    end

    it "sotto una chiave innocua il blocco resta leggibile, salvo i segreti al suo interno" do
      expect(scrubber.scrub_message('{"request":{"path":"/pay","api_key":"K","items":[1,2]}}'))
        .to eq('{"request":{"path":"/pay","api_key":"[FILTERED]","items":[1,2]}}')
    end

    it "numeri, booleani e null sotto una chiave sensibile restano come sono" do
      expect(scrubber.scrub_message('{"pin":1234,"session":null,"token":true}'))
        .to eq('{"pin":1234,"session":null,"token":true}')
    end

    # Il testo arriva tagliato prima del filtro (log dei server): un blocco senza chiusura nasconde
    # tutto fino alla fine, così un segreto non esce mai a metà.
    it "un blocco senza chiusura redige il testo fino alla fine" do
      expect(scrubber.scrub_message('avvio {"token":{"value":"SEC'))
        .to eq('avvio {"token":"[FILTERED]"')
    end

    it "un valore semplice senza chiusura redige il testo fino alla fine" do
      expect(scrubber.scrub_message('{"password":"hunt')).to eq('{"password":"[FILTERED]"')
    end

    it "un blocco oltre il tetto di lettura redige il testo fino alla fine" do
      enorme = %({"token":{"v":"#{"x" * (described_class::QUOTED_VALUE_SCAN_MAX_BYTES + 10)}"},"user":"mario"})

      expect(scrubber.scrub_message(enorme)).to eq("[FILTERED:scan_limit]")
    end

    it "la lettura a byte non sposta il testo non ASCII intorno al valore redatto" do
      expect(scrubber.scrub_message('città {"token":{"v":"è"}} però'))
        .to eq('città {"token":"[FILTERED]"} però')
    end

    it "redige un indirizzo email scritto per intero nel testo" do
      expect(scrubber.scrub_message("invio la ricevuta a mario.rossi+ordini@example.co.uk"))
        .to eq("invio la ricevuta a [FILTERED]")
    end

    # Nei log di sistema il nome di un servizio a istanze ha la stessa forma di un indirizzo email:
    # redigerlo renderebbe illeggibile proprio la sorgente che questo ticket voleva coprire.
    it "NON tocca i nomi dei servizi di sistema a istanze, che somigliano a un indirizzo email" do
      expect(scrubber.scrub_message("getty@tty1.service failed")).to eq("getty@tty1.service failed")
      expect(scrubber.scrub_message("user@1000.service stopped")).to eq("user@1000.service stopped")
    end

    it "NON tocca l'utente su una macchina: non è un indirizzo email e serve a capire il guasto" do
      expect(scrubber.scrub_message("ssh root@10.0.0.9 rifiutata")).to eq("ssh root@10.0.0.9 rifiutata")
    end
  end

  describe "#scrub_headers" do
    it "redige gli header di autenticazione e quelli che portano l'indirizzo di chi chiama" do
      redatti = scrubber.scrub_headers(
        "Accept" => "json", "Authorization" => "Bearer t", "X-Forwarded-For" => "1.2.3.4"
      )

      expect(redatti).to eq(
        "Accept" => "json", "Authorization" => "[FILTERED]", "X-Forwarded-For" => "[FILTERED]"
      )
    end
  end

  describe "#scrub_query_string" do
    it "redige i soli parametri sensibili e conserva la forma della stringa" do
      expect(scrubber.scrub_query_string("plan=pro&token=SECRET")).to eq("plan=pro&token=[FILTERED]")
    end
  end

  describe "#strip_query" do
    it "tiene indirizzo e percorso, butta la parte dopo il punto di domanda" do
      expect(scrubber.strip_query("https://x.test/a?b=c")).to eq("https://x.test/a")
    end

    it "un indirizzo senza query resta identico" do
      expect(scrubber.strip_query("https://x.test/a")).to eq("https://x.test/a")
    end
  end

  # Il canale performance scruba TUTTO il payload (non solo le sezioni libere) e per questo usa una
  # denylist ancorata al segmento: `span_id` contiene "pan", `mapping` contiene "pin". La ricorsione è
  # la stessa, il criterio no — ed è un punto di variazione dichiarato, non una copia dimenticata.
  describe "punti di variazione per il dominio" do
    let(:severo) do
      Class.new do
        include Ingest::PiiScrubbing

        def sensitive_key?(key) = key.to_s == "solo_questa"
        def url_key?(key) = key.to_s == "indirizzo"
      end.new
    end

    it "il criterio di chiave sensibile è sovrascrivibile" do
      expect(severo.scrub_value("solo_questa" => "x", "password" => "y"))
        .to eq("solo_questa" => "[FILTERED]", "password" => "y")
    end

    it "l'elenco delle chiavi che portano un indirizzo è sovrascrivibile" do
      expect(severo.scrub_value("indirizzo" => "https://x.test/a?b=c", "url" => "https://x.test/a?b=c"))
        .to eq("indirizzo" => "https://x.test/a", "url" => "https://x.test/a?b=c")
    end
  end

  # CYRA-1255 — le parole brevi contano solo come parola intera del nome, le lunghe ovunque.
  describe "nomi riservati e nomi innocui che ci somigliano" do
    let(:innocui) do
      %w[trace_id span_id parent_span_id mapping shipping company spinner panel author authored_by discard
         expand mailbox_count traccia mappatura azienda scarto]
    end
    let(:credenziali) do
      %w[auth x_auth credentials user_credential private_key private-key privateKey accessKey access_key
         jwt id_jwt otp otp_code]
    end
    let(:attaccati) do
      %w[userpassword creditcard cardholder cardnumber userpin pincode useremail authtoken userPIN PINCode]
    end
    let(:parole_brevi) { %w[pin user_pin pan card card_number cvv dob ssn mail e_mail] }

    it "i nomi innocui che contengono una parola breve restano leggibili" do
      innocui.each { |nome| expect(described_class.sensitive_name?(nome)).to be(false), nome }
    end

    it "le credenziali che prima passavano vengono riconosciute, anche con le maiuscole in mezzo" do
      credenziali.each { |nome| expect(described_class.sensitive_name?(nome)).to be(true), nome }
    end

    it "i nomi riservati scritti tutti attaccati restano riconosciuti" do
      attaccati.each { |nome| expect(described_class.sensitive_name?(nome)).to be(true), nome }
    end

    it "le parole brevi da sole o separate restano riconosciute" do
      parole_brevi.each { |nome| expect(described_class.sensitive_name?(nome)).to be(true), nome }
    end

    it "la stessa regola vale per le intestazioni" do
      expect(scrubber.scrub_headers("X-Mapping" => "a", "X-Auth" => "b", "X-Private-Key" => "c", "X-Card-Pin" => "d"))
        .to eq("X-Mapping" => "a", "X-Auth" => "[FILTERED]", "X-Private-Key" => "[FILTERED]", "X-Card-Pin" => "[FILTERED]")
    end

    it "la stessa regola vale per la query" do
      expect(scrubber.scrub_query_string("shipping=fast&pin=1234&company=acme&otp=99&cardholder=x"))
        .to eq("shipping=fast&pin=[FILTERED]&company=acme&otp=[FILTERED]&cardholder=[FILTERED]")
    end

    it "la stessa regola vale per il testo libero" do
      testo = %(span_id=abc auth=xyz {"privateKey":"k","mapping":"m","userpassword":"p"})
      expect(scrubber.scrub_message(testo))
        .to eq(%(span_id=abc auth=[FILTERED] {"privateKey":"[FILTERED]","mapping":"m","userpassword":"[FILTERED]"}))
    end

    it "tutti i canali lasciano leggibili gli stessi nomi innocui e nascondono le stesse credenziali" do
      canali = {
        errori: Errors::Ingest::Normalize.new(payload: {}), pulizia_errori: Errors::Ingest::Scrub.new(payload: {}),
        log: Logs::Ingest::Normalize.new(payload: {}), coda_log: Logs::Ingest::Scrub.new(payload: {}),
        server: Servers::Ingest::Normalize.new(payload: {}), eventi: Analytics::Ingest::Properties.new(raw: {}),
        coda_eventi: Analytics::Ingest::Scrub.new(payload: {}), misure: Metrics::Ingest::Normalize.new(payload: {})
      }
      canali.each do |canale, oggetto|
        innocui.each { |nome| expect(oggetto.send(:sensitive_key?, nome)).to be(false), "#{canale}: #{nome}" }
        credenziali.each { |nome| expect(oggetto.send(:sensitive_key?, nome)).to be(true), "#{canale}: #{nome}" }
      end

      tracce = Traces::Ingest::Decode.new(payload: {})
      innocui.each { |nome| expect(tracce.send(:sensitive_attribute?, nome)).to be(false), "tracce: #{nome}" }
      credenziali.each { |nome| expect(tracce.send(:sensitive_attribute?, nome)).to be(true), "tracce: #{nome}" }
    end

    # Le misure hanno una regola propria a parola intera e restano fuori: unificarle è un punto aperto.
    it "i canali della regola comune nascondono anche i nomi scritti tutti attaccati" do
      canali = [
        Errors::Ingest::Normalize.new(payload: {}), Errors::Ingest::Scrub.new(payload: {}),
        Logs::Ingest::Normalize.new(payload: {}), Logs::Ingest::Scrub.new(payload: {}),
        Servers::Ingest::Normalize.new(payload: {}), Analytics::Ingest::Properties.new(raw: {}),
        Analytics::Ingest::Scrub.new(payload: {})
      ]
      canali.each do |oggetto|
        attaccati.each { |nome| expect(oggetto.send(:sensitive_key?, nome)).to be(true), "#{oggetto.class}: #{nome}" }
      end
      tracce = Traces::Ingest::Decode.new(payload: {})
      attaccati.each { |nome| expect(tracce.send(:sensitive_attribute?, nome)).to be(true), "tracce: #{nome}" }
    end
  end

  # Scenario 1 del ticket: lo stesso dato sporco entra dai tre canali e ne esce ripulito allo stesso
  # modo. Non è una prova di implementazione: è la promessa che il ticket chiede di mantenere.
  describe "la stessa pulizia per errori, log e campioni dei server (Scenario 1)" do
    it "i tre canali usano lo stesso criterio di chiave sensibile" do
      expect(Errors::Ingest::Normalize.new(payload: {}).send(:sensitive_key?, "email")).to be(true)
      expect(Logs::Ingest::Normalize.new(payload: {}).send(:sensitive_key?, "email")).to be(true)
      expect(Servers::Ingest::Normalize.new(payload: {}).send(:sensitive_key?, "email")).to be(true)
    end

    it "un indirizzo con token dentro il testo esce redatto sia dagli errori sia dai log sia dai server" do
      testo = "GET /pay?token=SECRET&plan=pro"
      atteso = "GET /pay?token=[FILTERED]&plan=pro"

      errore = Errors::Ingest::Normalize.call(
        payload: { "breadcrumbs" => { "values" => [ { "message" => testo } ] } }
      )
      log = Logs::Ingest::Normalize.call(payload: { "message" => testo })
      server = Servers::Ingest::Normalize.call(
        payload: { "journal" => { "entries" => [ { "c" => "cur", "t" => 1, "p" => 3, "m" => testo } ] } }
      )

      expect(errore.payload.dig("breadcrumbs", "values", 0, "message")).to eq(atteso)
      expect(log.message).to eq(atteso)
      expect(server.journal_entries.first[:message]).to eq(atteso)
    end

    # CYRA-1123 — i log dei server si tagliano PRIMA del filtro: il blocco segreto arriva senza
    # chiusura, e dal segreto in poi non deve leggersi nulla.
    it "una riga di log del server tagliata a metà di un blocco segreto non lascia uscire il segreto" do
      riga = %(avvio {"token":{"value":"#{"S" * 2_000}"}} fine)

      server = Servers::Ingest::Normalize.call(
        payload: { "journal" => { "entries" => [ { "c" => "cur", "t" => 1, "p" => 3, "m" => riga } ] } }
      )

      expect(server.journal_entries.first[:message]).to eq('avvio {"token":"[FILTERED]"')
    end

    it "una data nel futuro viene riportata ad adesso su tutti e tre i canali" do
      freeze_time do
        errore = Errors::Ingest::Normalize.call(payload: { "timestamp" => 2.hours.from_now.to_i })
        log = Logs::Ingest::Normalize.call(
          payload: { "message" => "x", "timestamp" => 2.hours.from_now.to_i }
        )
        server = Servers::Ingest::Normalize.call(payload: { "recorded_at" => 2.hours.from_now.iso8601 })

        expect(errore.occurred_at).to eq(Time.current)
        expect(log.occurred_at).to eq(Time.current)
        expect(server.recorded_at).to eq(Time.current)
      end
    end
  end

  # Shared examples use fragments to avoid embedding credential-shaped strings.
  describe "typed redaction and home paths (CYRA-1142)" do
    cases = JSON.parse(Rails.root.join("spec/fixtures/ingest/secret_scrubbing_cases.json").read).fetch("cases")
                .map { |sample| sample.merge("input" => sample.fetch("input").join) }

    cases.each do |sample|
      it "#{sample.fetch("name")}: matches the common text contract" do
        expect(scrubber.scrub_message(sample.fetch("input"))).to eq(sample.fetch("expected"))
      end

      it "#{sample.fetch("name")}: matches the error channel" do
        expect(Errors::Ingest::Scrub.call(payload: sample.fetch("input"))).to eq(sample.fetch("expected"))
      end

      # Repeated scrubbing must preserve the label.
      it "#{sample.fetch("name")}: is idempotent" do
        once = scrubber.scrub_message(sample.fetch("input"))

        expect(scrubber.scrub_message(once)).to eq(once)
      end
    end

    it "includes sensitive and ordinary text" do
      expect(cases).to include(satisfy { |sample| sample["input"] != sample["expected"] })
      expect(cases).to include(satisfy { |sample| sample["input"] == sample["expected"] })
    end

    it "covers each recognized type" do
      kinds = described_class::SECRET_SHAPES.keys + [ described_class::URL_PASSWORD_KIND ]
      expected = cases.map { |sample| sample.fetch("expected") }.join("\n")

      kinds.each { |kind| expect(expected).to include(described_class.placeholder_for(kind)) }
    end

    # Check every stored field.
    it "removes GitHub credentials from every stored error field" do
      key = "ghp_#{"0" * 32}FAKE"
      error = Errors::Ingest::Normalize.call(
        payload: { "message" => "push refused with #{key}",
                   "exception" => [ { "type" => "AuthError", "value" => "token #{key} non valido" } ] }
      )

      expect(error.payload.to_json).not_to include(key)
      expect(error.payload.to_json).to include("[FILTERED:github_token]")
      expect(error.title).not_to include(key)
    end

    # Keep the rest of the log readable.
    it "keeps log text around Slack credentials readable" do
      log = Logs::Ingest::Normalize.call(payload: { "message" => "send failed with xoxb-#{"0" * 10}-FAKEFAKEFAKEFAKE, retry in 5 minutes" })

      expect(log.message).to eq("send failed with [FILTERED:slack_token], retry in 5 minutes")
    end

    # Assemble synthetic identifiers only at runtime.
    it "filters recognized values in system logs" do
      key = "AKIA" + "Z" * 16
      expect(key).to match(/\A(?:AKIA|ASIA)[A-Z0-9]{16}\z/)
      server = Servers::Ingest::Normalize.call(
        payload: { "journal" => { "entries" => [ { "c" => "cur", "t" => 1, "p" => 3, "m" => "aws #{key} refused" } ] } }
      )

      expect(server.journal_entries.first[:message]).to eq("aws [FILTERED:aws_access_key] refused")
      expect(server.journal_entries.to_s).not_to include(key)
    end

    it "filters recognized values and home directories in performance data" do
      key = "ASIA" + "7" * 16
      expect(key).to match(/\A(?:AKIA|ASIA)[A-Z0-9]{16}\z/)
      # Use the actual metrics normalizer.
      expect_any_instance_of(Metrics::Ingest::Scrub).to receive(:scrub_message).at_least(:once).and_call_original
      metric = Metrics::Ingest::Normalize.call(
        payload: { "kind" => "slow_method", "label" => "Sync#run", "duration_ms" => 1200,
                   "extra" => { "note" => "called with #{key} from /Users/mario/app/sync.rb" } }
      )

      expect(metric.payload.dig("extra", "note")).to eq("called with [FILTERED:aws_access_key] from ~/app/sync.rb")
      expect(metric.payload.to_json).not_to include(key, "mario")
    end

    # Keep the path relative to the home folder.
    it "removes the username from a home path in a trace" do
      error = Errors::Ingest::Normalize.call(
        payload: { "exception" => { "values" => [ {
          "type" => "Boom", "value" => "x",
          "stacktrace" => { "frames" => [ { "filename" => "/Users/mario/progetti/app/src/main.js",
                                            "abs_path" => "/Users/mario/progetti/app/src/main.js", "in_app" => true } ] }
        } ] } }
      )

      frame = error.payload.dig("exception", "values", 0, "stacktrace", "frames", 0)
      expect(frame).to include("filename" => "~/progetti/app/src/main.js", "abs_path" => "~/progetti/app/src/main.js")
      expect(error.payload.to_json).not_to include("mario")
    end

    it "groups matching errors from different home directories" do
      payload = ->(home) do
        { "exception" => { "values" => [ { "type" => "Boom", "value" => "x",
          "stacktrace" => { "frames" => [ { "filename" => "#{home}/app/main.js", "function" => "run", "in_app" => true } ] } } ] } }
      end

      expect(Errors::Fingerprint.call(payload: payload.call("/Users/mario")))
        .to eq(Errors::Fingerprint.call(payload: payload.call("/home/luigi")))
    end
  end
end
