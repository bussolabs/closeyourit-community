# frozen_string_literal: true

require "rails_helper"

RSpec.describe "Api::V1::Pageviews (ingest bearer)", type: :request do
  include ActiveJob::TestHelper

  describe "stable identifiers across job retries" do
    [ :single, :batch ].each do |shape|
      it "replays the serialized #{shape} job after a post-write failure without duplicates" do
        base = pageview.except("event_id")
        body = if shape == :single
          base
        else
          [ base, base.deep_dup, base.merge("event_id" => nil),
            base.merge("event_id" => ""), base.merge("event_id" => "   "),
            base.merge("event_id" => "provided"), { "hostname" => "" }, 42 ]
        end
        post "/api/v1/projects/#{project.id}/pageviews", params: body.to_json, headers: headers
        expect(response).to have_http_status(:accepted)
        expected = shape == :single ? 1 : 6
        expect(response.parsed_body.dig("data", "accepted")).to eq(expected)
        queued = enqueued_jobs.find { |entry| entry[:job] == Analytics::IngestJob }.deep_dup
        args = ActiveJob::Arguments.deserialize(queued.fetch(:args)).first
        ids = args.fetch(:payload).first(expected).map { |item| item.fetch("event_id") }
        expect(ids.uniq.size).to eq(expected)
        expect(ids).to all(be_present)
        expect(ids.last).to eq("provided") if shape == :batch
        expect(ids.first).to match(/\A[0-9a-f]{8}-(?:[0-9a-f]{4}-){3}[0-9a-f]{12}\z/)

        allow(Analytics::Ingest::Record).to receive(:call).and_wrap_original do |original, **kwargs|
          original.call(**kwargs)
          raise "failure after write"
        end
        expect { Analytics::IngestJob.perform_now(**args) }.to raise_error("failure after write")
        expect(project.analytics_pageviews.count).to eq(expected)
        allow(Analytics::Ingest::Record).to receive(:call).and_call_original
        retry_args = ActiveJob::Arguments.deserialize(queued.fetch(:args)).first
        Analytics::IngestJob.perform_now(**retry_args)
        expect(project.analytics_pageviews.pluck(:event_id)).to match_array(ids)
      end
    end
  end

  let(:organization) { create(:organization) }
  # analytics_enabled: true → l'ingest è gata dal toggle Settings "Raccogli analytics" (opt-in, default false).
  let(:project) { create(:project, organization:, analytics_enabled: true) }
  let(:environment) { create(:environment, organization:).tap { |e| project.environments << e } }
  let(:secret) do
    Projects::Tokens::Issue.call(
      project:, name: "Browser", host: "bugs.example.com", environment:
    ).value[:secret]
  end
  let(:chrome_ua) do
    "Mozilla/5.0 (Macintosh; Intel Mac OS X 10_15_7) AppleWebKit/537.36 (KHTML, like Gecko) Chrome/126.0.0.0 Safari/537.36"
  end
  let(:headers) do
    { "Authorization" => "Bearer #{secret}", "CONTENT_TYPE" => "application/json",
      "HTTP_USER_AGENT" => chrome_ua, "REMOTE_ADDR" => "203.0.113.9" }
  end

  def pageview(over = {})
    { "event_id" => SecureRandom.uuid, "hostname" => "www.example.test", "path" => "/articles/foo",
      "occurred_at" => Time.current.iso8601 }.merge(over)
  end

  it_behaves_like "private ingest boundary", "pageviews", Analytics::IngestJob, Analytics::Ingest::Record, :call do
    let(:privacy_payload) do
      pageview("path" => "/#{privacy_marker}?customer=#{privacy_email}",
               "referrer" => "https://example.test/private?auth=#{privacy_token}",
               "properties" => { "note" => privacy_email }, "unused" => privacy_token)
    end
  end

  it "preserves the queued anonymous identity and deduplicates scrubbed visits" do
    body = pageview("path" => "/checkout?email=private-1210@example.test",
                    "referrer" => "https://referrer.test/private?token=private-secret",
                    "properties" => { "email" => "private-1210@example.test", "plan" => "pro" })
    post "/api/v1/projects/#{project.id}/pageviews", params: body.to_json, headers: headers
    queued = enqueued_jobs.find { |item| item[:job] == Analytics::IngestJob }
    context = ActiveJob::Arguments.deserialize(queued["arguments"]).first.fetch(:context)
    # The same job runs twice on purpose: prosopite would read the repeated lookup as an N+1.
    Prosopite.pause { 2.times { Analytics::IngestJob.deserialize(queued).perform_now } }

    row = project.analytics_pageviews.sole
    expect(row.visitor_hash).to eq(context.fetch(:visitor_hash))
    expect(row.path).to eq("/checkout")
    expect(row.referrer_host).to eq("referrer.test")
    expect(row.properties).to eq("plan" => "pro")
  end

  it "bearer valido + array → 202 { data: { accepted } } e un solo IngestJob batch" do
    body = [ pageview, pageview, pageview ]
    expect do
      post "/api/v1/projects/#{project.id}/pageviews", params: body.to_json, headers: headers
    end.to have_enqueued_job(Analytics::IngestJob).once

    expect(response).to have_http_status(:accepted)
    expect(response.parsed_body.dig("data", "accepted")).to eq(3)
  end

  it "accetta anche un singolo oggetto" do
    expect do
      post "/api/v1/projects/#{project.id}/pageviews", params: pageview.to_json, headers: headers
    end.to have_enqueued_job(Analytics::IngestJob).once

    expect(response.parsed_body.dig("data", "accepted")).to eq(1)
  end

  it "end-to-end: il job crea i pageview con visitor_hash e browser/os derivati" do
    perform_enqueued_jobs do
      post "/api/v1/projects/#{project.id}/pageviews", params: [ pageview, pageview ].to_json, headers: headers
    end

    expect(project.analytics_pageviews.count).to eq(2)
    row = project.analytics_pageviews.first
    expect(row.visitor_hash).to match(/\A[0-9a-f]{64}\z/)
    expect(row.browser).to eq("Chrome")
    expect(row.os).to eq("macOS")
  end

  it "BOUNDARY PII: gli argomenti del job non contengono MAI ip né user_agent raw" do
    post "/api/v1/projects/#{project.id}/pageviews", params: pageview.to_json, headers: headers

    raw_args = enqueued_jobs.last[:args].to_json
    expect(raw_args).not_to include("203.0.113.9")
    expect(raw_args).not_to include("Mozilla")
    expect(raw_args).to include("visitor_hash")
  end

  it "geo: il country risolto dall'IP finisce nella riga; l'IP resta fuori (consumato inline)" do
    allow(Analytics::Geo).to receive(:country_code).with("203.0.113.9").and_return("IT")
    perform_enqueued_jobs do
      post "/api/v1/projects/#{project.id}/pageviews", params: pageview.to_json, headers: headers
    end

    expect(project.analytics_pageviews.sole.country_code).to eq("IT")
  end

  it "geo: DB assente in test → country_code nil, l'ingest non fallisce" do
    perform_enqueued_jobs do
      post "/api/v1/projects/#{project.id}/pageviews", params: pageview.to_json, headers: headers
    end

    expect(project.analytics_pageviews.sole.country_code).to be_nil
  end

  it "stesso visitatore nello stesso giorno → stesso visitor_hash; IP diverso → hash diverso" do
    perform_enqueued_jobs do
      post "/api/v1/projects/#{project.id}/pageviews", params: pageview.to_json, headers: headers
      post "/api/v1/projects/#{project.id}/pageviews", params: pageview.to_json, headers: headers
      post "/api/v1/projects/#{project.id}/pageviews", params: pageview.to_json,
           headers: headers.merge("REMOTE_ADDR" => "198.51.100.7")
    end

    hashes = project.analytics_pageviews.pluck(:visitor_hash)
    expect(hashes.tally.values.sort).to eq([ 1, 2 ])
  end

  it "normalizza referrer esterno al solo hostname e scarta il referrer same-host" do
    perform_enqueued_jobs do
      post "/api/v1/projects/#{project.id}/pageviews", params: [
        pageview("referrer" => "https://www.google.com/search?q=closeyourit"),
        pageview("referrer" => "https://www.example.test/altra-pagina")
      ].to_json, headers: headers
    end

    expect(project.analytics_pageviews.pluck(:referrer_host)).to contain_exactly("www.google.com", nil)
  end

  it "persiste gli UTM e tronca la query dal path" do
    perform_enqueued_jobs do
      post "/api/v1/projects/#{project.id}/pageviews", params: pageview(
        "path" => "/landing?utm_source=newsletter", "utm_source" => "newsletter", "utm_medium" => "email"
      ).to_json, headers: headers
    end

    row = project.analytics_pageviews.sole
    expect(row.path).to eq("/landing")
    expect(row.utm_source).to eq("newsletter")
    expect(row.utm_medium).to eq("email")
  end

  it "custom event (name) end-to-end: la riga porta il nome dell'evento" do
    perform_enqueued_jobs do
      post "/api/v1/projects/#{project.id}/pageviews", params: pageview("name" => "Signup").to_json, headers: headers
    end

    expect(project.analytics_pageviews.sole.name).to eq("Signup")
  end

  it "idempotenza: stesso event_id due volte → una sola riga" do
    body = pageview("event_id" => "11111111-2222-3333-4444-555555555555")
    perform_enqueued_jobs do
      post "/api/v1/projects/#{project.id}/pageviews", params: body.to_json, headers: headers
      post "/api/v1/projects/#{project.id}/pageviews", params: body.to_json, headers: headers
    end

    expect(project.analytics_pageviews.count).to eq(1)
  end

  context "toggle 'Raccogli analytics' OFF sul progetto" do
    let(:project) { create(:project, organization:, analytics_enabled: false) }

    it "202 { accepted: 0 } senza enqueue: l'ingest è gata dal toggle" do
      expect do
        post "/api/v1/projects/#{project.id}/pageviews", params: [ pageview, pageview ].to_json, headers: headers
      end.not_to have_enqueued_job(Analytics::IngestJob)

      expect(response).to have_http_status(:accepted)
      expect(response.parsed_body.dig("data", "accepted")).to eq(0)
      expect(project.analytics_pageviews.count).to eq(0)
    end
  end

  it "richiesta da bot/crawler → 202 { accepted: 0 } senza enqueue" do
    expect do
      post "/api/v1/projects/#{project.id}/pageviews", params: pageview.to_json,
           headers: headers.merge("HTTP_USER_AGENT" => "Mozilla/5.0 (compatible; Googlebot/2.1)")
    end.not_to have_enqueued_job(Analytics::IngestJob)

    expect(response).to have_http_status(:accepted)
    expect(response.parsed_body.dig("data", "accepted")).to eq(0)
  end

  it "User-Agent assente → trattato come bot (nessun browser reale), accepted: 0" do
    expect do
      post "/api/v1/projects/#{project.id}/pageviews", params: pageview.to_json,
           headers: headers.except("HTTP_USER_AGENT")
    end.not_to have_enqueued_job(Analytics::IngestJob)

    expect(response.parsed_body.dig("data", "accepted")).to eq(0)
  end

  it "senza bearer → 401" do
    post "/api/v1/projects/#{project.id}/pageviews", params: pageview.to_json,
         headers: { "CONTENT_TYPE" => "application/json" }
    expect(response).to have_http_status(:unauthorized)
  end

  it "BOLA: project_id del path ≠ progetto del token → 404 con envelope" do
    other = create(:project, organization:)
    post "/api/v1/projects/#{other.id}/pageviews", params: pageview.to_json, headers: headers
    expect(response).to have_http_status(:not_found)
    expect(response.parsed_body.dig("error", "code")).to eq("R404-PAGEVIEW-001")
  end

  it "batch oltre ANALYTICS_MAX_BATCH → 413 R413-PAGEVIEW-002, nessun job" do
    body = Array.new(Analytics::Constants::MAX_BATCH + 1) { pageview }
    expect do
      post "/api/v1/projects/#{project.id}/pageviews", params: body.to_json, headers: headers
    end.not_to have_enqueued_job(Analytics::IngestJob)

    expect(response).to have_http_status(:content_too_large)
    expect(response.parsed_body.dig("error", "code")).to eq("R413-PAGEVIEW-002")
  end

  it "batch non vuoto interamente scartato (senza hostname/path) → 422 R422-PAGEVIEW-004" do
    expect do
      post "/api/v1/projects/#{project.id}/pageviews", params: [ { "foo" => "bar" } ].to_json, headers: headers
    end.not_to have_enqueued_job(Analytics::IngestJob)

    expect(response).to have_http_status(:unprocessable_content)
    expect(response.parsed_body.dig("error", "code")).to eq("R422-PAGEVIEW-004")
  end

  it "batch parziale (validi + scartabili) → 202 col conteggio dei soli validi" do
    perform_enqueued_jobs do
      post "/api/v1/projects/#{project.id}/pageviews",
           params: [ pageview, { "foo" => "bar" } ].to_json, headers: headers
    end

    expect(response.parsed_body.dig("data", "accepted")).to eq(1)
    expect(project.analytics_pageviews.count).to eq(1)
  end

  it "body malformato → 422 R422-PAGEVIEW-001" do
    post "/api/v1/projects/#{project.id}/pageviews", params: "{non-json", headers: headers
    expect(response).to have_http_status(:unprocessable_content)
    expect(response.parsed_body.dig("error", "code")).to eq("R422-PAGEVIEW-001")
  end

  describe "authenticated gateway redelivery (CYRA-1258)" do
    let(:gateway_secret) { "gateway-shared-secret" }
    let(:occurred_at) { Time.current.iso8601 }
    let(:gateway_headers) do
      headers.merge("X-CloseYourIt-Request-Id" => "gw-req-1", "X-CloseYourIt-Gateway-Secret" => gateway_secret)
    end

    before do
      allow(ENV).to receive(:[]).and_call_original
      allow(ENV).to receive(:[]).with("INGEST_GATEWAY_SECRET").and_return(gateway_secret)
    end

    def anonymous_pageviews
      %w[/a /b].map { |path| pageview("path" => path, "occurred_at" => occurred_at).except("event_id") }
    end

    def deliver(body, with_headers)
      perform_enqueued_jobs do
        post "/api/v1/projects/#{project.id}/pageviews", params: body.to_json, headers: with_headers
      end
      expect(response).to have_http_status(:accepted)
    end

    it "does not add visits on replay" do
      deliver(anonymous_pageviews, gateway_headers)
      expect(project.analytics_pageviews.count).to eq(2)

      deliver(anonymous_pageviews, gateway_headers)

      expect(project.analytics_pageviews.count).to eq(2)
      expect(project.analytics_pageviews.pluck(:event_id)).to all(match(/\A\h{8}-\h{4}-\h{4}-\h{4}-\h{12}\z/))
    end

    it "keeps independent public visits" do
      deliver(anonymous_pageviews, gateway_headers.except("X-CloseYourIt-Gateway-Secret"))
      deliver(anonymous_pageviews, gateway_headers.merge("X-CloseYourIt-Gateway-Secret" => "wrong"))

      expect(project.analytics_pageviews.count).to eq(4)
    end

    it "preserves client pageview identifiers" do
      client_id = SecureRandom.uuid
      deliver([ pageview("event_id" => client_id) ], gateway_headers.merge("X-CloseYourIt-Request-Id" => "gw-a"))
      deliver([ pageview("event_id" => client_id) ], gateway_headers.merge("X-CloseYourIt-Request-Id" => "gw-b"))

      expect(project.analytics_pageviews.pluck(:event_id)).to eq([ client_id ])
    end
  end
end
