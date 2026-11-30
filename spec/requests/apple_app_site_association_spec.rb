# frozen_string_literal: true

require "rails_helper"

# CYRA-1277 — il documento che Apple scarica per sapere quali link apre l'app iPhone. Apple non segue
# rinvii e applica la prima regola che combacia: le prove leggono le regole come le legge Apple.
RSpec.describe "Apple app site association", type: :request do
  let(:path) { "/.well-known/apple-app-site-association" }
  let(:configured) { { "APPLE_TEAM_ID" => "TEAM123456", "IOS_BUNDLE_ID" => "it.closeyour.app" } }

  def with_env(values)
    stub_const("ENV", ENV.to_hash.except("APPLE_TEAM_ID", "IOS_BUNDLE_ID").merge(values))
  end

  def components
    response.parsed_body.dig("applinks", "details", 0, "components")
  end

  # Le wildcard di Apple: `*` vale zero o più caratteri, `?` uno solo. Qui valgono anche "/", che è
  # la lettura più larga: se l'autorizzazione regge così, regge anche con quella stretta.
  def apple_regex(pattern)
    Regexp.new("\\A#{Regexp.escape(pattern).gsub('\\*', '.*').gsub('\\?', '.')}\\z")
  end

  # Prima regola che combacia: un'esclusione nega, un'inclusione autorizza, nessuna regola nega.
  def authorized?(url_path)
    rule = components.find { |component| apple_regex(component["/"]).match?(url_path) }
    rule.present? && !rule["exclude"]
  end

  # Ogni GET dell'applicazione con i parametri riempiti da un UUID: le pagine del sito vere.
  def site_paths(uuid)
    Rails.application.routes.routes.filter_map do |route|
      next unless route.verb.to_s.include?("GET") || route.verb.to_s.empty?

      route.path.spec.to_s.sub("(.:format)", "").gsub(/\(.*?\)/, "").gsub(/[:*][a-z_]+/, uuid).presence
    end.uniq
  end

  context "con i codici dell'app configurati" do
    before { with_env(configured) }

    it "risponde senza rinvii col JSON e l'appID di team e bundle" do
      get path

      expect(response).to have_http_status(:ok)
      expect(response.headers["Location"]).to be_nil
      expect(response.media_type).to eq("application/json")
      expect(response.parsed_body.dig("applinks", "details", 0, "appIDs")).to eq([ "TEAM123456.it.closeyour.app" ])
    end

    it "risponde senza rinvii sugli host che l'app può dichiarare" do
      %w[www.closeyour.it app.closeyour.it].each do |host|
        host! host
        get path

        expect(response).to have_http_status(:ok), "#{host} risponde #{response.status}"
        expect(response.headers["Location"]).to be_nil
      end
    end

    # R-3: sull'apex vince il redirect al www, e Apple non lo segue. L'app non deve dichiararlo.
    it "sull'apex rinvia al www, quindi l'apex non va dichiarato" do
      host! "closeyour.it"
      get path

      expect(response).to have_http_status(:moved_permanently)
      expect(response.headers["Location"]).to eq("https://www.closeyour.it#{path}")
    end

    it "autorizza la scheda di un ticket" do
      ticket_id = SecureRandom.uuid
      get path

      expect(authorized?("/member/tickets/#{ticket_id}")).to be(true)
      expect(Rails.application.routes.recognize_path("/member/tickets/#{ticket_id}"))
        .to include(controller: "member/tickets", action: "show")
    end

    it "non autorizza nessun'altra pagina del sito" do
      ticket_id = SecureRandom.uuid
      get path

      autorizzate = site_paths(ticket_id).select { |url_path| authorized?(url_path) }

      expect(autorizzate).to eq([ "/member/tickets/#{ticket_id}" ])
    end

    it "lascia nel browser elenco, creazione e sotto-pagine del ticket" do
      ticket_id = SecureRandom.uuid
      get path

      [ "/member/tickets", "/member/tickets/", "/member/tickets/new", "/member/tickets/list",
        "/member/tickets/#{ticket_id}/edit", "/member/tickets/#{ticket_id}/automation",
        "/member/tickets/#{ticket_id}/", "/member/projects/#{ticket_id}", "/", "/cli/v1/tickets/#{ticket_id}" ].each do |url_path|
        expect(authorized?(url_path)).to be(false), "#{url_path} non deve aprirsi nell'app"
      end
    end
  end

  context "senza i codici dell'app" do
    { "senza nessuno dei due" => {},
      "senza il team" => { "IOS_BUNDLE_ID" => "it.closeyour.app" },
      "senza il bundle" => { "APPLE_TEAM_ID" => "TEAM123456" },
      "con valori vuoti" => { "APPLE_TEAM_ID" => "", "IOS_BUNDLE_ID" => " " } }.each do |caso, values|
      it "#{caso} risponde come una pagina che non esiste" do
        with_env(values)
        get path

        expect(response).to have_http_status(:not_found)
        expect(response.body).to be_empty
      end
    end
  end
end
