# frozen_string_literal: true

require "rails_helper"

# CYRA-1201: l'avvio del device-flow è anonimo e ogni chiamata salva una concessione. Senza freno uno
# script in ciclo riempiva la tabella. rack-attack è disabilitato nei test (spec/support/rack_attack.rb):
# il block si prova da solo, come rack_attack_auth_spec, e il confine dal vivo con un memory store,
# come rack_attack_workers_health_spec.
RSpec.describe "Rack::Attack — avvio device-flow CLI", type: :request do
  def attack_request(path, method: "POST", ip: "203.0.113.7")
    Rack::Attack::Request.new(Rack::MockRequest.env_for(path, method: method, "REMOTE_ADDR" => ip))
  end

  let(:throttle) { Rack::Attack.throttles.fetch("cli_device_authorize/ip") }

  describe "throttle cli_device_authorize/ip" do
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

    it "NON matcha il poll del token, che ha il suo freno per device_code" do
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

  describe "dal vivo" do
    around do |example|
      original = Rack::Attack.cache.store
      Rack::Attack.cache.store = ActiveSupport::Cache::MemoryStore.new
      Rack::Attack.enabled = true
      freeze_time { example.run } # tutte le chiamate nello stesso minuto: la finestra non si azzera a metà
    ensure
      Rack::Attack.enabled = false
      Rack::Attack.cache.store = original
    end

    def authorize!(ip: "203.0.113.7")
      post "/cli/device/authorize", params: { client_name: "closeyourit-cli/1.0" }, env: { "REMOTE_ADDR" => ip }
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

      expect(response).to have_http_status(:too_many_requests)
      expect(response.parsed_body.dig("error", "code")).to eq("R429-SYSTEM-001")
      expect(response.headers["Retry-After"].to_i).to be_between(1, 60)
    end

    it "un altro indirizzo non paga la raffica del primo" do
      allow_n_plus_one { 11.times { authorize! } }
      expect(response).to have_http_status(:too_many_requests)

      authorize!(ip: "198.51.100.9")

      expect(response).to have_http_status(:created)
    end
  end
end
