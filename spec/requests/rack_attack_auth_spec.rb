# frozen_string_literal: true

require "rails_helper"

# CYRA-170 FIX-1: il login e il secondo fattore devono essere rate-limitati. rack-attack è disabilitato
# nei test (spec/support/rack_attack.rb) → i throttle si verificano invocando direttamente il loro block
# sul path/metodo, come rack_attack_ingest_spec.
RSpec.describe "Rack::Attack — auth", type: :request do
  def attack_request(path, method: "POST")
    Rack::Attack::Request.new(Rack::MockRequest.env_for(path, method: method, "REMOTE_ADDR" => "203.0.113.7"))
  end

  { "login/ip" => "/login", "two_factor/ip" => "/login/2fa", "password_reset/ip" => "/passwords" }.each do |rule, path|
    [ "", "/", ".json", ".json/" ].each do |suffix|
      it "throttles #{path}#{suffix} under #{rule}" do
        throttle = Rack::Attack.throttles.fetch(rule)
        expect(throttle.block.call(attack_request("#{path}#{suffix}"))).to eq("203.0.113.7")
      end
    end
  end

  describe "throttle login/ip" do
    let(:throttle) { Rack::Attack.throttles.fetch("login/ip") }

    it "matcha il POST /login (path reale del login, non /session)" do
      expect(throttle.block.call(attack_request("/login"))).to eq("203.0.113.7")
    end

    it "NON matcha /session (path errato che lasciava il login non protetto)" do
      expect(throttle.block.call(attack_request("/session"))).to be_nil
    end

    it "NON matcha il GET /login (solo il POST)" do
      expect(throttle.block.call(attack_request("/login", method: "GET"))).to be_nil
    end
  end

  # CYRA-1245: il limite per IP non vede chi distribuisce i tentativi su molti indirizzi contro una
  # sola email. Il secondo limite conta per email, ripulita come la salva l'account, e non la scrive
  # mai in chiaro: la chiave finisce nella cache dei contatori e nel log del throttle scattato.
  describe "throttle login/email (CYRA-1245)" do
    let(:throttle) { Rack::Attack.throttles.fetch("login/email") }
    let(:email) { "mario.rossi@example.com" }

    def login_request(email, ip: "203.0.113.7", path: "/login", method: "POST")
      Rack::Attack::Request.new(
        Rack::MockRequest.env_for(path, method: method, params: { email: email, password: "sbagliata" }, "REMOTE_ADDR" => ip)
      )
    end

    def json_login_request(body)
      Rack::Attack::Request.new(
        Rack::MockRequest.env_for("/login", method: "POST", input: body, "CONTENT_TYPE" => "application/json",
                                             "REMOTE_ADDR" => "203.0.113.7")
      )
    end

    it "conta per email: 10 tentativi ogni 5 minuti" do
      expect(throttle.limit).to eq(10)
      expect(throttle.period).to eq(5.minutes.to_i)
    end

    it "dà la stessa chiave alla stessa email da indirizzi diversi" do
      expect(throttle.block.call(login_request(email, ip: "198.51.100.1")))
        .to eq(throttle.block.call(login_request(email, ip: "198.51.100.2")))
    end

    it "ignora maiuscole e spazi, come Accounts::Account" do
      plain = throttle.block.call(login_request(email))

      expect(plain).to be_present
      expect(throttle.block.call(login_request("  Mario.Rossi@EXAMPLE.com \n"))).to eq(plain)
    end

    it "dà chiavi diverse a email diverse" do
      expect(throttle.block.call(login_request(email))).not_to eq(throttle.block.call(login_request("altra@example.com")))
    end

    it "legge l'email anche da un corpo JSON" do
      expect(throttle.block.call(json_login_request({ email: email, password: "x" }.to_json)))
        .to eq(throttle.block.call(login_request(email)))
    end

    it "fa vincere la query sul corpo, come i params del controller" do
      request = Rack::Attack::Request.new(
        Rack::MockRequest.env_for("/login?email=#{CGI.escape(email)}", method: "POST", params: { email: "altra@example.com" })
      )

      expect(throttle.block.call(request)).to eq(throttle.block.call(login_request(email)))
    end

    it "manda un corpo JSON oltre il tetto in un contatore solo" do
      padded = { email: email, padding: "x" * Rack::Attack::CLI_DEVICE_TOKEN_BODY_MAX_BYTES }.to_json

      expect(throttle.block.call(json_login_request(padded))).to eq(Rack::Attack::LOGIN_OVERSIZED_KEY)
    end

    it "NON scrive l'email nella chiave: è un HMAC troncato" do
      key = throttle.block.call(login_request(email))

      expect(key).to match(/\A\h{32}\z/)
      expect(key).not_to include("mario", "example")
      expect(key).not_to eq(Digest::SHA256.hexdigest(email)[0, 32])
    end

    it "NON scrive l'email nella riga di log del throttle scattato" do
      request = login_request(email)
      request.env["rack.attack.matched"] = "login/email"
      request.env["rack.attack.match_discriminator"] = throttle.block.call(request)
      lines = []
      allow(Rails.logger).to receive(:warn) { |line| lines << line }

      ActiveSupport::Notifications.instrument("throttle.rack_attack", request: request)

      expect(lines.join).to include("rule=login/email", "discriminator=#{request.env['rack.attack.match_discriminator']}")
      expect(lines.join).not_to include("mario", "example.com")
    end

    it "torna nil per un'email assente, vuota, non stringa o illeggibile" do
      expect(throttle.block.call(login_request(nil))).to be_nil
      expect(throttle.block.call(login_request("   "))).to be_nil
      expect(throttle.block.call(login_request([ email ]))).to be_nil
      expect(throttle.block.call(login_request({ "a" => email }))).to be_nil
      expect(throttle.block.call(login_request((+"\xFF@example.com").force_encoding(Encoding::BINARY)))).to be_nil
      expect(throttle.block.call(json_login_request("{rotto"))).to be_nil
    end

    it "NON matcha il GET /login né altri path" do
      expect(throttle.block.call(login_request(email, method: "GET"))).to be_nil
      expect(throttle.block.call(login_request(email, path: "/login/2fa"))).to be_nil
      expect(throttle.block.call(login_request(email, path: "/passwords"))).to be_nil
    end

    it "matcha anche con estensione di formato e trailing slash" do
      expect(throttle.block.call(login_request(email, path: "/login.json/"))).to eq(throttle.block.call(login_request(email)))
    end

    # rack-attack conta su una cache condivisa (in test un null_store che non incrementa): serve un
    # memory store perché il contatore avanzi davvero, come rack_attack_share_analytics_spec.
    describe "confine dei tentativi" do
      around do |example|
        original = Rack::Attack.cache.store
        Rack::Attack.cache.store = ActiveSupport::Cache::MemoryStore.new
        example.run
        Rack::Attack.cache.store = original
      end

      it "blocca l'undicesimo tentativo sulla stessa email anche se ogni tentativo arriva da un IP diverso" do
        ip_throttle = Rack::Attack.throttles.fetch("login/ip")
        requests = (1..11).map { |n| login_request(email, ip: "198.51.100.#{n}") }

        results = requests.map { |request| throttle.matched_by?(request) }

        expect(results.first(10)).to all(be(false))
        expect(results.last).to be(true)
        expect(requests.map { |request| ip_throttle.matched_by?(request) }).to all(be(false))
      end

      it "conta insieme le varianti con maiuscole e spazi" do
        10.times { |n| throttle.matched_by?(login_request(n.even? ? email : " MARIO.ROSSI@example.com ")) }

        expect(throttle.matched_by?(login_request("Mario.Rossi@Example.com"))).to be(true)
      end

      it "lascia passare chi sbaglia la password un paio di volte" do
        2.times { expect(throttle.matched_by?(login_request(email))).to be(false) }
      end

      it "non blocca un'altra email quando una ha esaurito i tentativi" do
        11.times { throttle.matched_by?(login_request(email)) }

        expect(throttle.matched_by?(login_request(email))).to be(true)
        expect(throttle.matched_by?(login_request("altra@example.com"))).to be(false)
      end
    end
  end

  describe "throttle two_factor/ip" do
    let(:throttle) { Rack::Attack.throttles.fetch("two_factor/ip") }

    it "matcha il POST /login/2fa (challenge del secondo fattore)" do
      expect(throttle.block.call(attack_request("/login/2fa"))).to eq("203.0.113.7")
    end

    it "NON matcha il GET /login/2fa (solo il POST)" do
      expect(throttle.block.call(attack_request("/login/2fa", method: "GET"))).to be_nil
    end
  end

  # CYRA-249: chiusa /signup, l'accettazione di un invito è l'unica richiesta anonima che crea un
  # account. Il token è firmato e non si indovina, ma il freno c'è comunque — come su login e reset.
  describe "throttle invitation_accept/ip" do
    let(:throttle) { Rack::Attack.throttles.fetch("invitation_accept/ip") }

    it "matcha il PATCH /invitations/:token (accettazione)" do
      expect(throttle.block.call(attack_request("/invitations/abc123", method: "PATCH"))).to eq("203.0.113.7")
    end

    it "matcha il PUT /invitations/:token (stesso update, verbo alternativo dei form)" do
      expect(throttle.block.call(attack_request("/invitations/abc123", method: "PUT"))).to eq("203.0.113.7")
    end

    it "NON matcha il GET del modulo (solo l'invio)" do
      expect(throttle.block.call(attack_request("/invitations/abc123/edit", method: "GET"))).to be_nil
    end
  end

  # CYRA-719: entrare nei panni di un altro utente è la capacità god più pericolosa e non aveva alcun
  # freno. Il codice a sei cifre chiesto sull'avvio (re-auth) sarebbe indovinabile a raffica senza limite.
  describe "throttle impersonation/ip (CYRA-719)" do
    let(:throttle) { Rack::Attack.throttles.fetch("impersonation/ip") }

    it "matcha il POST /impersonation (avvio)" do
      expect(throttle.block.call(attack_request("/impersonation"))).to eq("203.0.113.7")
    end

    it "matcha anche con estensione di formato: .json non aggira il limite" do
      expect(throttle.block.call(attack_request("/impersonation.json"))).to eq("203.0.113.7")
    end

    it "NON matcha il DELETE /impersonation (l'uscita non va mai frenata)" do
      expect(throttle.block.call(attack_request("/impersonation", method: "DELETE"))).to be_nil
    end

    it "NON matcha il GET /impersonation/new (la pagina di conferma non spende tentativi)" do
      expect(throttle.block.call(attack_request("/impersonation/new", method: "GET"))).to be_nil
    end
  end

  describe "throttle two_factor_manage/ip (FIX-I)" do
    let(:throttle) { Rack::Attack.throttles.fetch("two_factor_manage/ip") }

    it "matcha il POST /account/2fa/enable (attivazione)" do
      expect(throttle.block.call(attack_request("/account/2fa/enable"))).to eq("203.0.113.7")
    end

    it "matcha il DELETE /account/2fa (disattivazione)" do
      expect(throttle.block.call(attack_request("/account/2fa", method: "DELETE"))).to eq("203.0.113.7")
    end

    it "NON matcha il GET /account/2fa (lettura, solo POST/DELETE)" do
      expect(throttle.block.call(attack_request("/account/2fa", method: "GET"))).to be_nil
    end
  end
end
