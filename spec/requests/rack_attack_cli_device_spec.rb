# frozen_string_literal: true

require "rails_helper"

# CYRA-1201: l'avvio del device-flow è anonimo e ogni chiamata salva una concessione. Senza freno uno
# script in ciclo riempiva la tabella. rack-attack è disabilitato nei test (spec/support/rack_attack.rb):
# il block si prova da solo, come rack_attack_auth_spec, e il confine dal vivo con un memory store,
# come rack_attack_workers_health_spec.
#
# CYRA-1237: il poll del token ha un freno per IP, che conta anche i codici inventati, e quello per
# codice legge il JSON che manda la CLI ufficiale (closeyourit-cli, device-flow.ts) — prima cercava il
# codice solo tra i campi di un form, e non scattava mai.
RSpec.describe "Rack::Attack — device-flow CLI", type: :request do
  def attack_request(path, method: "POST", ip: "203.0.113.7", **options)
    Rack::Attack::Request.new(Rack::MockRequest.env_for(path, method: method, "REMOTE_ADDR" => ip, **options))
  end

  # Il corpo esatto della CLI ufficiale: POST JSON con il solo device_code.
  def json_poll_request(body, path: "/cli/device/token", content_type: "application/json")
    attack_request(path, input: body, "CONTENT_TYPE" => content_type)
  end

  describe "throttle cli_device_authorize/ip" do
    let(:throttle) { Rack::Attack.throttles.fetch("cli_device_authorize/ip") }

    [ "", "/", ".json", ".json/" ].each do |suffix|
      it "matcha il POST /cli/device/authorize#{suffix} per IP" do
        expect(throttle.block.call(attack_request("/cli/device/authorize#{suffix}"))).to eq("203.0.113.7")
      end
    end

    it "conta per indirizzo: due IP hanno due chiavi diverse" do
      expect(throttle.block.call(attack_request("/cli/device/authorize", ip: "198.51.100.9"))).to eq("198.51.100.9")
    end

    it "NON matcha il GET (solo l'avvio scrive)" do
      expect(throttle.block.call(attack_request("/cli/device/authorize", method: "GET"))).to be_nil
    end

    it "NON matcha il poll del token, che ha i suoi freni per IP e per codice" do
      expect(throttle.block.call(attack_request("/cli/device/token"))).to be_nil
    end

    it "NON matcha path che iniziano allo stesso modo" do
      expect(throttle.block.call(attack_request("/cli/device/authorizex"))).to be_nil
      expect(throttle.block.call(attack_request("/cli/device/authorize/extra"))).to be_nil
    end

    it "10 avvii al minuto" do
      expect(throttle.limit).to eq(10)
      expect(throttle.period).to eq(60)
    end
  end

  describe "throttle cli_device_token/ip" do
    let(:throttle) { Rack::Attack.throttles.fetch("cli_device_token/ip") }

    [ "", "/", ".json", ".json/" ].each do |suffix|
      it "matcha il POST /cli/device/token#{suffix} per IP" do
        expect(throttle.block.call(attack_request("/cli/device/token#{suffix}"))).to eq("203.0.113.7")
      end
    end

    it "conta anche senza codice né corpo: il codice inventato non serve a sfuggirgli" do
      expect(throttle.block.call(json_poll_request("{}"))).to eq("203.0.113.7")
    end

    it "NON matcha il GET né l'avvio" do
      expect(throttle.block.call(attack_request("/cli/device/token", method: "GET"))).to be_nil
      expect(throttle.block.call(attack_request("/cli/device/authorize"))).to be_nil
    end

    it "NON matcha path che iniziano allo stesso modo" do
      expect(throttle.block.call(attack_request("/cli/device/tokenx"))).to be_nil
      expect(throttle.block.call(attack_request("/cli/device/token/extra"))).to be_nil
    end

    it "60 poll al minuto: cinque accessi insieme dalla stessa rete, a 12 al minuto ciascuno" do
      expect(throttle.limit).to eq(60)
      expect(throttle.period).to eq(60)
    end
  end

  describe "throttle cli_device_token/code" do
    let(:throttle) { Rack::Attack.throttles.fetch("cli_device_token/code") }
    let(:code) { "real-device-code-1237" }

    def key_for(request) = throttle.block.call(request)

    it "legge il codice dal JSON della CLI ufficiale" do
      expect(key_for(json_poll_request({ device_code: code }.to_json))).to be_present
    end

    it "dà la stessa chiave a JSON, form e content type con charset: cambiare formato non azzera il conto" do
      json = key_for(json_poll_request({ device_code: code }.to_json))
      charset = key_for(json_poll_request({ device_code: code }.to_json, content_type: "application/json; charset=utf-8"))
      form = key_for(attack_request("/cli/device/token", params: { device_code: code }))

      expect([ charset, form ]).to all(eq(json))
    end

    [ "/", ".json", ".json/" ].each do |suffix|
      it "conta anche /cli/device/token#{suffix} sullo stesso codice" do
        expect(key_for(json_poll_request({ device_code: code }.to_json, path: "/cli/device/token#{suffix}")))
          .to eq(key_for(json_poll_request({ device_code: code }.to_json)))
      end
    end

    it "codici diversi hanno chiavi diverse" do
      expect(key_for(json_poll_request({ device_code: "other" }.to_json)))
        .not_to eq(key_for(json_poll_request({ device_code: code }.to_json)))
    end

    it "la chiave non è il codice né il digest con cui il DB riconosce la concessione" do
      key = key_for(json_poll_request({ device_code: code }.to_json))
      db_digest = Digest::SHA256.hexdigest(code)

      expect(key).to match(/\A\h{32}\z/)
      expect(key).not_to include(code)
      expect(db_digest).not_to include(key)
      expect(db_digest).not_to start_with(key[0, 8])
    end

    it "riavvolge il corpo: il controller lo rilegge intatto dall'inizio" do
      body = { device_code: code }.to_json
      request = json_poll_request(body)
      key_for(request)

      input = request.get_header("rack.input")
      expect(input.pos).to eq(0)
      expect(input.read).to eq(body)
    end

    it "senza codice nel corpo vale quello in query, come per Rails" do
      expect(key_for(json_poll_request("{}", path: "/cli/device/token?device_code=#{code}")))
        .to eq(key_for(json_poll_request({ device_code: code }.to_json)))
    end

    # Rails fa `request_parameters.merge(query_parameters)`: il controller interroga il codice in query.
    it "il codice in query vince su quello nel corpo, come per Rails" do
      expect(key_for(json_poll_request({ device_code: "other" }.to_json, path: "/cli/device/token?device_code=#{code}")))
        .to eq(key_for(json_poll_request({ device_code: code }.to_json)))
    end

    it "il codice in query vince anche su quello di un form" do
      request = attack_request("/cli/device/token?device_code=#{code}", params: { device_code: "other" })

      expect(key_for(request)).to eq(key_for(json_poll_request({ device_code: code }.to_json)))
    end

    it "il codice in query vince anche su un corpo oltre 4 KB" do
      body = { device_code: "other", padding: "x" * 5.kilobytes }.to_json

      expect(key_for(json_poll_request(body, path: "/cli/device/token?device_code=#{code}")))
        .to eq(key_for(json_poll_request({ device_code: code }.to_json)))
    end

    [ "text/x-json", "application/jsonrequest", "Application/JSON" ].each do |content_type|
      it "legge il corpo anche con #{content_type}, che Rails analizza come JSON" do
        expect(key_for(json_poll_request({ device_code: code }.to_json, content_type:)))
          .to eq(key_for(json_poll_request({ device_code: code }.to_json)))
      end
    end

    it "un content type malformato non dà chiave per codice e non rompe la richiesta" do
      expect(key_for(json_poll_request({ device_code: code }.to_json, content_type: "nonsense"))).to be_nil
    end

    {
      "corpo vuoto" => "",
      "JSON rotto" => "{\"device_code\":",
      "JSON che non è un oggetto" => "[\"real-device-code-1237\"]",
      "codice numerico" => "{\"device_code\":1237}",
      "codice oggetto" => "{\"device_code\":{\"a\":1}}",
      "codice vuoto" => "{\"device_code\":\"\"}"
    }.each do |label, body|
      it "#{label}: nessuna chiave per codice, e il corpo resta intatto" do
        request = json_poll_request(body)

        expect(key_for(request)).to be_nil
        input = request.get_header("rack.input")
        expect(input.pos).to eq(0)
        expect(input.read).to eq(body)
      end
    end

    it "un corpo oltre 4 KB si ferma al tetto e cade nel contatore condiviso, intatto per il controller" do
      body = { device_code: code, padding: "x" * 5.kilobytes }.to_json
      request = json_poll_request(body)

      expect(key_for(request)).to eq(Rack::Attack::CLI_DEVICE_TOKEN_OVERSIZED_KEY)
      input = request.get_header("rack.input")
      expect(input.pos).to eq(0)
      expect(input.read).to eq(body)
    end

    it "un corpo di 4 KB esatti si legge ancora" do
      prefix = { device_code: code, padding: "" }.to_json
      body = prefix.sub("\"padding\":\"\"", "\"padding\":\"#{'x' * (4.kilobytes - prefix.bytesize)}\"")

      expect(body.bytesize).to eq(4.kilobytes)
      expect(key_for(json_poll_request(body))).to eq(key_for(json_poll_request({ device_code: code }.to_json)))
    end

    it "un input che non si riavvolge non viene toccato" do
      input = Object.new
      def input.read(*) = raise("letto")
      request = attack_request("/cli/device/token", "CONTENT_TYPE" => "application/json")
      request.set_header("rack.input", input)

      expect(key_for(request)).to be_nil
    end

    it "NON matcha il GET né l'avvio" do
      expect(key_for(attack_request("/cli/device/token?device_code=#{code}", method: "GET"))).to be_nil
      expect(key_for(json_poll_request({ device_code: code }.to_json, path: "/cli/device/authorize"))).to be_nil
    end

    it "30 poll al minuto per codice" do
      expect(throttle.limit).to eq(30)
      expect(throttle.period).to eq(60)
    end
  end

  describe "dal vivo" do
    let(:store) { ActiveSupport::Cache::MemoryStore.new }

    around do |example|
      original = Rack::Attack.cache.store
      Rack::Attack.cache.store = store
      Rack::Attack.enabled = true
      freeze_time { example.run } # tutte le chiamate nello stesso minuto: la finestra non si azzera a metà
    ensure
      Rack::Attack.enabled = false
      Rack::Attack.cache.store = original
    end

    # Le richieste come le manda la CLI ufficiale: JSON nel corpo, JSON in risposta.
    def cli_post(path, body, ip: "203.0.113.7")
      post path, params: body.to_json,
                 headers: { "Content-Type" => "application/json", "Accept" => "application/json" },
                 env: { "REMOTE_ADDR" => ip }
    end

    def authorize!(ip: "203.0.113.7")
      post "/cli/device/authorize", params: { client_name: "closeyourit-cli/1.0" }, env: { "REMOTE_ADDR" => ip }
    end

    def poll!(device_code, ip: "203.0.113.7", path: "/cli/device/token")
      cli_post(path, { device_code: }, ip:)
    end

    def expect_throttled
      expect(response).to have_http_status(:too_many_requests)
      expect(response.parsed_body.dig("error", "code")).to eq("R429-SYSTEM-001")
      expect(response.parsed_body.dig("error", "details")).to be_nil # la CLI lo legge come temporaneo
      expect(response.headers["Retry-After"].to_i).to be_between(1, 60)
    end

    def capture_log
      io = StringIO.new
      logger = ActiveSupport::Logger.new(io)
      logger.level = Logger::DEBUG
      Rails.logger.broadcast_to(logger)
      yield
      io.string
    ensure
      Rails.logger.stop_broadcasting_to(logger)
    end

    # Più richieste per example: le stesse query a ogni avvio sono il controllo ripetuto, non un N+1
    # di produzione — fuori dallo scan.
    it "lascia passare 10 avvii dallo stesso IP e rifiuta l'11° senza salvarlo, dicendo quanto aspettare" do
      allow_n_plus_one do
        10.times do
          authorize!
          expect(response).to have_http_status(:created)
        end
      end

      expect { authorize! }.not_to change(Accounts::DeviceGrant, :count)

      expect_throttled
    end

    it "un altro indirizzo non paga la raffica del primo" do
      allow_n_plus_one { 11.times { authorize! } }
      expect(response).to have_http_status(:too_many_requests)

      authorize!(ip: "198.51.100.9")

      expect(response).to have_http_status(:created)
    end

    describe "poll del token" do
      let(:account) { create(:account) }
      let(:organization) { create(:organization) }

      before { create(:membership, account:, organization:) }

      def start_login(ip: "203.0.113.7")
        cli_post("/cli/device/authorize", { client_name: "closeyourit-cli/1.0" }, ip:)
        response.parsed_body["data"]
      end

      it "60 poll con codici inventati passano fino al rifiuto del codice, il 61° con un codice vero è rifiutato per IP" do
        allow_n_plus_one do
          60.times do |i|
            poll!("invented-#{i}")
            expect(response).to have_http_status(:unauthorized)
          end
        end
        device_code = start_login(ip: "198.51.100.9")["device_code"]

        poll!(device_code)

        expect_throttled
        expect(response.body).not_to include("access_token")
      end

      it "61 poll dallo stesso IP con lo stesso codice inventato sono rifiutati" do
        allow_n_plus_one { 60.times { poll!("invented") } }

        poll!("invented")

        expect_throttled
      end

      it "il limite conta insieme le richieste con e senza estensione o barra finale" do
        allow_n_plus_one do
          15.times do |i|
            poll!("a-#{i}")
            poll!("b-#{i}", path: "/cli/device/token.json")
            poll!("c-#{i}", path: "/cli/device/token/")
            poll!("d-#{i}", path: "/cli/device/token.json/")
          end
        end
        expect(response).to have_http_status(:unauthorized)

        poll!("e", path: "/cli/device/token.json")

        expect_throttled
      end

      it "un codice vero interrogato da molti indirizzi si ferma al 31° poll, nel formato della CLI" do
        device_code = start_login["device_code"]

        allow_n_plus_one do
          30.times do |i|
            poll!(device_code, ip: "192.0.2.#{i + 1}")
            expect(response).not_to have_http_status(:too_many_requests)
          end
        end

        poll!(device_code, ip: "192.0.2.200")

        expect_throttled
      end

      it "un codice vero in query non sfugge cambiando a ogni giro il codice nel corpo" do
        device_code = start_login["device_code"]

        allow_n_plus_one do
          30.times do |i|
            cli_post("/cli/device/token?device_code=#{device_code}", { device_code: "decoy-#{i}" }, ip: "192.0.2.#{i + 1}")
            expect(response).not_to have_http_status(:too_many_requests)
          end
        end

        cli_post("/cli/device/token?device_code=#{device_code}", { device_code: "decoy-last" }, ip: "192.0.2.200")

        expect_throttled
      end

      it "la raffica di un indirizzo non ferma il poll di un altro indirizzo" do
        allow_n_plus_one { 61.times { |i| poll!("invented-#{i}") } }
        expect(response).to have_http_status(:too_many_requests)

        poll!("invented-other", ip: "198.51.100.9")

        expect(response).to have_http_status(:unauthorized)
      end

      it "un accesso normale arriva in fondo con i limiti accesi: avvia, approva, riceve il token" do
        data = start_login
        expect(response).to have_http_status(:created)

        poll!(data["device_code"])
        expect(response.parsed_body.dig("error", "details", "oauth_error")).to eq("authorization_pending")

        grant = Accounts::DeviceGrant.find_by!(user_code: data["user_code"])
        Accounts::Devices::Approve.call(grant:, account:, organization:)

        # Il poll successivo arriva dopo l'intervallo, come quello della CLI: senza, risponderebbe slow_down.
        grant.update_column(:last_polled_at, grant.interval.seconds.ago)
        poll!(data["device_code"])

        expect(response).to have_http_status(:created)
        expect(response.parsed_body.dig("data", "access_token")).to start_with("cyi_u_")
      end

      it "il codice non finisce né nella cache dei contatori né nella riga di log del rifiuto" do
        device_code = start_login["device_code"]

        output = capture_log do
          allow_n_plus_one { 31.times { |i| poll!(device_code, ip: "192.0.2.#{i + 1}") } }
        end
        expect_throttled

        keys = store.instance_variable_get(:@data).keys
        expect(keys.grep(/cli_device_token\/code/)).not_to be_empty
        expect(keys.join("\n")).not_to include(device_code, Digest::SHA256.hexdigest(device_code))
        throttled_line = output.lines.grep(/\[rack-attack\] throttled/).join
        expect(throttled_line).to include("rule=cli_device_token/code")
        expect(throttled_line).not_to include(Digest::SHA256.hexdigest(device_code))
        expect(output).not_to include(device_code)
      end
    end
  end
end
